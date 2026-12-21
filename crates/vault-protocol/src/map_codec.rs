//! Current typed message maps. Security hashes use separate semantic preimages.
use super::*;
use crate::logical_manifest::LogicalOperationId;
use crate::map_cbor::{Fields, Schema, fields};
use crate::signing_round::{
    SigningRoundDigest, SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponse,
    SigningRoundResponseItem,
};
use minicbor::{Decoder, Encoder, encode::Write};
macro_rules! enc {
    ($value:expr) => {
        $value.map_err(|_| Error::CborEncode)?
    };
}
pub(crate) fn key<W: Write>(e: &mut Encoder<W>, k: u8) -> Result<(), Error> {
    enc!(e.u8(k));
    Ok(())
}
pub(crate) fn digest<W: Write>(e: &mut Encoder<W>, k: u8, v: &[u8]) -> Result<(), Error> {
    key(e, k)?;
    enc!(e.bytes(v));
    Ok(())
}
pub(crate) fn uint<W: Write>(e: &mut Encoder<W>, k: u8, v: u64) -> Result<(), Error> {
    key(e, k)?;
    enc!(e.u64(v));
    Ok(())
}
pub(crate) fn start<W: Write>(e: &mut Encoder<W>, count: u64) -> Result<(), Error> {
    enc!(e.map(count));
    Ok(())
}

pub(crate) fn fixed<const N: usize>(f: &Fields<'_>, k: u8) -> Result<[u8; N], Error> {
    Decoder::new(f.require(k)?)
        .bytes()
        .map_err(|_| Error::CborDecode)?
        .try_into()
        .map_err(|_| Error::InvalidFixedLength { expected: N })
}
fn number(f: &Fields<'_>, k: u8) -> Result<u64, Error> {
    Decoder::new(f.require(k)?)
        .u64()
        .map_err(|_| Error::CborDecode)
}
pub(crate) fn small(f: &Fields<'_>, k: u8) -> Result<u8, Error> {
    u8::try_from(number(f, k)?).map_err(|_| Error::CborShape)
}
fn index(f: &Fields<'_>, k: u8) -> Result<u32, Error> {
    u32::try_from(number(f, k)?).map_err(|_| Error::CborShape)
}
pub(crate) fn bytes<'a>(f: &Fields<'a>, k: u8) -> Result<&'a [u8], Error> {
    Decoder::new(f.require(k)?)
        .bytes()
        .map_err(|_| Error::CborDecode)
}
pub(crate) fn array_values(bytes: &[u8], max: usize) -> Result<Vec<&[u8]>, Error> {
    let mut d = Decoder::new(bytes);
    let count = d
        .array()
        .map_err(|_| Error::CborDecode)?
        .ok_or(Error::IndefiniteCbor)?;
    if count > max as u64 || count > (bytes.len() - d.position()) as u64 {
        return Err(Error::ResourceLimit);
    }
    let mut result = Vec::new();
    result
        .try_reserve_exact(count as usize)
        .map_err(|_| Error::ResourceLimit)?;
    for _ in 0..count {
        let a = d.position();
        d.skip().map_err(|_| Error::CborDecode)?;
        result.push(&bytes[a..d.position()]);
    }
    Ok(result)
}
pub(crate) fn signatures<W: Write>(
    e: &mut Encoder<W>,
    values: &[ActionSignature],
) -> Result<(), Error> {
    enc!(e.array(values.len() as u64));
    for s in values {
        enc!(e.array(3));
        enc!(e.u8(s.pool as u8));
        enc!(e.u32(s.action_index));
        enc!(e.bytes(&s.signature));
    }
    Ok(())
}
struct DecodedSignatures(Vec<ActionSignature>);
impl Drop for DecodedSignatures {
    fn drop(&mut self) {
        for value in &mut self.0 {
            value.signature.zeroize();
        }
    }
}
pub(crate) fn signature_count(bytes: &[u8], maximum: usize) -> Result<usize, Error> {
    let count = Decoder::new(bytes)
        .array()
        .map_err(|_| Error::CborDecode)?
        .ok_or(Error::IndefiniteCbor)?;
    let count = usize::try_from(count).map_err(|_| Error::ResourceLimit)?;
    if count == 0 || count > maximum {
        return Err(Error::ActionSignatureCount(count));
    }
    Ok(count)
}

pub(crate) fn read_signatures(bytes: &[u8]) -> Result<Vec<ActionSignature>, Error> {
    let values = array_values(bytes, MAX_ACTION_SIGNATURES)?;
    // Reserve only the bounded tuple count. Each signature owns its bytes.
    let mut result = DecodedSignatures(Vec::new());
    result
        .0
        .try_reserve_exact(values.len())
        .map_err(|_| Error::ResourceLimit)?;
    for value in values {
        let mut d = Decoder::new(value);
        if d.array().map_err(|_| Error::CborDecode)? != Some(3) {
            return Err(Error::CborShape);
        }
        let pool = PoolId::try_from(d.u8().map_err(|_| Error::CborDecode)?)?;
        let action_index = d.u32().map_err(|_| Error::CborDecode)?;
        let raw = d.bytes().map_err(|_| Error::CborDecode)?;
        if raw.len() != pool.signature_bytes() {
            return Err(Error::InvalidFixedLength {
                expected: pool.signature_bytes(),
            });
        }
        result.0.push(ActionSignature {
            pool,
            action_index,
            signature: raw.into(),
        });
    }
    validate_action_signatures(&result.0)?;
    Ok(std::mem::take(&mut result.0))
}
pub(crate) fn encode<W: Write>(message: &Message, e: &mut Encoder<W>) -> Result<(), Error> {
    match message {
        Message::AccountExport(a) => {
            start(
                e,
                5 + u64::from(a.display_name.is_some()) + 2 * u64::from(a.pq_keys.is_some()),
            )?;
            uint(e, 2, a.network as u64)?;
            uint(e, 3, a.account_index.into())?;
            digest(e, 4, a.seed_fingerprint.as_bytes())?;
            key(e, 5)?;
            enc!(e.str(&a.canonical_ufvk));
            digest(e, 6, a.account_commitment.as_bytes())?;
            if let Some(name) = &a.display_name {
                key(e, 21)?;
                enc!(e.str(name));
            }
            if let Some(keys) = &a.pq_keys {
                key(e, 23)?;
                keys.encode_value(e)?;
                digest(e, 24, keys.binding_signature().ok_or(Error::CborShape)?)?;
            }
        }
        Message::SigningRoundRequest(r) => crate::signing_round::encode_request_body(e, r)?,
        Message::SigningRoundResponse(r) => crate::signing_round::encode_response_parts(e, r)?,
    }
    Ok(())
}

pub(crate) fn decode(kind: UrMessageType, body: &[u8]) -> Result<Message, Error> {
    decode_pending(kind, body, false)
}

pub(crate) fn decode_pending(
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
    let schema = match kind {
        UrMessageType::Account => Schema::Account,
        UrMessageType::RoundRequest => Schema::RoundRequest,
        UrMessageType::RoundResponse => Schema::RoundResponse,
        UrMessageType::Unknown => {
            return Err(Error::UnsupportedRequest);
        }
    };
    let f = fields(body, schema)?;
    match kind {
        UrMessageType::Account => {
            if body.len() > 2048 {
                return Err(Error::ResourceLimit);
            }
            let mut a = AccountExport::new(
                NetworkId::try_from(small(&f, 2)?)?,
                index(&f, 3)?,
                SeedFingerprint(fixed(&f, 4)?),
                Decoder::new(f.require(5)?)
                    .str()
                    .map_err(|_| Error::CborDecode)?
                    .to_owned(),
            )?;
            let checked = (|| {
                if a.account_commitment.0 != fixed(&f, 6)? {
                    return Err(Error::AccountCommitmentMismatch);
                }
                if let Some(value) = f.get(21) {
                    let name = Decoder::new(value).str().map_err(|_| Error::CborDecode)?;
                    if name.len() > 64 {
                        return Err(Error::ResourceLimit);
                    }
                    a.display_name = Some(name.to_owned());
                }
                if let Some(value) = f.get(23) {
                    a.pq_keys = Some(
                        crate::pq_keys::AccountPqKeys::decode_value(value)?
                            .with_binding_signature(fixed(&f, 24)?),
                    );
                } else if f.get(24).is_some() {
                    return Err(Error::CborShape);
                }
                Ok(())
            })();
            if let Err(error) = checked {
                a.canonical_ufvk.zeroize();
                #[cfg(test)]
                record_ufvk_temp_cleanup(a.canonical_ufvk.is_empty());
                return Err(error);
            }
            Ok(Message::AccountExport(a))
        }
        UrMessageType::RoundRequest => {
            let network = NetworkId::try_from(small(&f, 3)?)?;
            let account = AccountCommitment(fixed(&f, 4)?);
            let items = array_values(f.require(9)?, signing_limits::MEMBERS)?;
            let mut children = Vec::new();
            children
                .try_reserve_exact(items.len())
                .map_err(|_| Error::ResourceLimit)?;
            let mut total = 0usize;
            for raw in items {
                let item = fields(raw, Schema::RoundChild)?;
                let pczt = bytes(&item, 3)?;
                validate_pczt(pczt)?;
                total = total.checked_add(pczt.len()).ok_or(Error::ResourceLimit)?;
                if total > crate::MAX_SIGNING_TOTAL_PCZT_BYTES {
                    return Err(Error::ResourceLimit);
                }
                let request = SigningRequest::new(
                    RequestId(fixed(&item, 2)?),
                    network,
                    account,
                    sensitive::copy_bytes(pczt)?,
                )?;
                if request.request_digest.0 != fixed(&item, 4)? {
                    return Err(Error::RequestDigestMismatch);
                }
                children.push(SigningRoundRequestChild::new(index(&item, 1)?, request));
            }
            let value = SigningRoundRequest::new(
                LogicalOperationId::new(fixed(&f, 2)?),
                network,
                account,
                children,
            )?;
            Ok(Message::SigningRoundRequest(Box::new(value)))
        }
        UrMessageType::RoundResponse => {
            let account = AccountCommitment(fixed(&f, 4)?);
            let items = array_values(f.require(10)?, signing_limits::MEMBERS)?;
            let mut total = 0usize;
            for raw in &items {
                let count = signature_count(raw, MAX_ACTION_SIGNATURES)?;
                total = total.checked_add(count).ok_or(Error::ResourceLimit)?;
                if total > signing_limits::SIGNATURES {
                    return Err(Error::ActionSignatureCount(total));
                }
            }
            let mut children = Vec::new();
            children
                .try_reserve_exact(items.len())
                .map_err(|_| Error::ResourceLimit)?;
            for raw in items {
                children.push(SigningRoundResponseItem::new(read_signatures(raw)?));
            }
            let mut sapling_proof_keys = Vec::new();
            if let Some(raw) = f.get(11) {
                let entries = array_values(raw, 2)?;
                if entries.is_empty() {
                    return Err(Error::CborShape);
                }
                for entry in entries {
                    let mut decoder = Decoder::new(entry);
                    if decoder.array().map_err(|_| Error::CborDecode)? != Some(2) {
                        return Err(Error::CborShape);
                    }
                    let scope = crate::SaplingProofKeyScope::try_from(
                        decoder.u8().map_err(|_| Error::CborDecode)?,
                    )?;
                    let bytes = decoder.bytes().map_err(|_| Error::CborDecode)?;
                    sapling_proof_keys
                        .push(crate::ScopedSaplingProofKey::from_bytes(scope, bytes)?);
                    if decoder.position() != entry.len() {
                        return Err(Error::CborShape);
                    }
                }
            }
            let value = SigningRoundResponse {
                pending_bonsai,
                operation_id: LogicalOperationId::new(fixed(&f, 2)?),
                network: NetworkId::try_from(small(&f, 3)?)?,
                account_commitment: account,
                round_digest: SigningRoundDigest::new(fixed(&f, 7)?),
                aggregate_review_hash: ReviewHash(fixed(&f, 8)?),
                children,
                sapling_proof_keys,
            };
            crate::signing_round::validate_response_shape(&value)?;
            if body.len() > value.limit().bytes {
                return Err(Error::EnvelopeTooLarge(body.len()));
            }
            Ok(Message::SigningRoundResponse(Box::new(value)))
        }
        UrMessageType::Unknown => Err(Error::UnsupportedRequest),
    }
}

#[cfg(test)]
mod signature_allocation_tests {
    use super::*;

    #[test]
    fn decoded_signatures_use_one_exact_allocation() {
        let values: Vec<ActionSignature> = (0..17)
            .map(|action_index| ActionSignature {
                pool: PoolId::Orchard,
                action_index,
                signature: [0x5a; 64].into(),
            })
            .collect();
        let mut e = Encoder::new(Vec::new());
        signatures(&mut e, &values).unwrap();
        let decoded = read_signatures(&e.into_writer()).unwrap();
        assert_eq!(decoded.len(), 17);
        assert_eq!(decoded.capacity(), decoded.len());
    }
}
