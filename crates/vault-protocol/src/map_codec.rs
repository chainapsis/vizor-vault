//! Current typed message maps. Security hashes use separate semantic preimages.
use super::*;
use crate::logical_manifest::{LogicalManifestDigest, LogicalOperationId, LogicalSigningManifest};
use crate::map_cbor::{Fields, Schema, fields};
use crate::signing_round::{
    AcceptedPrefixDigest, SigningRoundDigest, SigningRoundRequest, SigningRoundRequestChild,
    SigningRoundResponse, SigningRoundResponseItem,
};
use minicbor::{Decoder, Encoder, encode::Write};
macro_rules! enc {
    ($value:expr) => {
        $value.map_err(|_| Error::CborEncode)?
    };
}
fn key<W: Write>(e: &mut Encoder<W>, k: u8) -> Result<(), Error> {
    enc!(e.u8(k));
    Ok(())
}
fn digest<W: Write>(e: &mut Encoder<W>, k: u8, v: &[u8]) -> Result<(), Error> {
    key(e, k)?;
    enc!(e.bytes(v));
    Ok(())
}
fn uint<W: Write>(e: &mut Encoder<W>, k: u8, v: u64) -> Result<(), Error> {
    key(e, k)?;
    enc!(e.u64(v));
    Ok(())
}
fn start<W: Write>(e: &mut Encoder<W>, count: u64, version: u8) -> Result<(), Error> {
    enc!(e.map(count));
    uint(e, 1, version.into())
}
fn fixed<const N: usize>(f: &Fields<'_>, k: u8) -> Result<[u8; N], Error> {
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
fn small(f: &Fields<'_>, k: u8) -> Result<u8, Error> {
    u8::try_from(number(f, k)?).map_err(|_| Error::CborShape)
}
fn index(f: &Fields<'_>, k: u8) -> Result<u32, Error> {
    u32::try_from(number(f, k)?).map_err(|_| Error::CborShape)
}
fn bytes<'a>(f: &Fields<'a>, k: u8) -> Result<&'a [u8], Error> {
    Decoder::new(f.require(k)?)
        .bytes()
        .map_err(|_| Error::CborDecode)
}
fn version(f: &Fields<'_>, expected: u8) -> Result<(), Error> {
    let v = small(f, 1)?;
    if v != expected {
        Err(Error::UnsupportedVersion(v))
    } else {
        Ok(())
    }
}
fn array_values(bytes: &[u8], max: usize) -> Result<Vec<&[u8]>, Error> {
    let mut d = Decoder::new(bytes);
    let count = d
        .array()
        .map_err(|_| Error::CborDecode)?
        .ok_or(Error::IndefiniteCbor)?;
    if count as u64 > max as u64 {
        return Err(Error::ResourceLimit);
    }
    let mut result = Vec::with_capacity(count as usize);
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
fn read_signatures(bytes: &[u8]) -> Result<Vec<ActionSignature>, Error> {
    let mut result = DecodedSignatures(Vec::new());
    for value in array_values(bytes, MAX_ACTION_SIGNATURES)? {
        let mut d = Decoder::new(value);
        if d.array().map_err(|_| Error::CborDecode)? != Some(3) {
            return Err(Error::CborShape);
        }
        result.0.push(ActionSignature {
            pool: PoolId::try_from(d.u8().map_err(|_| Error::CborDecode)?)?,
            action_index: d.u32().map_err(|_| Error::CborDecode)?,
            signature: read_fixed(&mut d)?,
        });
    }
    validate_action_signatures(&result.0)?;
    Ok(std::mem::take(&mut result.0))
}
pub(crate) fn encode_software_version<W: Write>(
    e: &mut Encoder<W>,
    version: Option<[u16; 3]>,
) -> Result<(), Error> {
    if let Some(version) = version {
        key(e, 20)?;
        enc!(e.array(3));
        for part in version {
            enc!(e.u16(part));
        }
    }
    Ok(())
}
fn metadata_version(fields: &Fields<'_>) -> Result<Option<[u16; 3]>, Error> {
    fields.get(20).map(software).transpose()
}
fn software(bytes: &[u8]) -> Result<[u16; 3], Error> {
    let mut d = Decoder::new(bytes);
    if d.array().map_err(|_| Error::CborDecode)? != Some(3) {
        return Err(Error::CborShape);
    }
    Ok([
        d.u16().map_err(|_| Error::CborDecode)?,
        d.u16().map_err(|_| Error::CborDecode)?,
        d.u16().map_err(|_| Error::CborDecode)?,
    ])
}

pub(crate) fn encode<W: Write>(message: &Message, e: &mut Encoder<W>) -> Result<(), Error> {
    match message {
        Message::AccountExport(a) => {
            start(
                e,
                6 + u64::from(a.software_version.is_some()) + u64::from(a.display_name.is_some()),
                ACCOUNT_VERSION,
            )?;
            uint(e, 2, a.network as u64)?;
            uint(e, 3, a.account_index.into())?;
            digest(e, 4, a.seed_fingerprint.as_bytes())?;
            key(e, 5)?;
            enc!(e.str(&a.canonical_ufvk));
            digest(e, 6, a.account_commitment.as_bytes())?;
            if let Some(v) = a.software_version {
                key(e, 20)?;
                enc!(e.array(3));
                for part in v {
                    enc!(e.u16(part));
                }
            }
            if let Some(name) = &a.display_name {
                key(e, 21)?;
                enc!(e.str(name));
            }
        }
        Message::SigningRequest(r) => {
            start(e, 6, SIGN_REQUEST_VERSION)?;
            digest(e, 2, r.request_id.as_bytes())?;
            uint(e, 3, r.network as u64)?;
            digest(e, 4, r.account_commitment.as_bytes())?;
            digest(e, 5, r.pczt())?;
            digest(e, 6, r.request_digest.as_bytes())?;
        }
        Message::SigningResponse(r) => encode_signing_response(e, r)?,
        Message::IndependentBatchRequest(r) => {
            start(e, 9, BATCH_REQUEST_VERSION)?;
            digest(e, 2, r.batch_id.as_bytes())?;
            uint(e, 3, r.network as u64)?;
            digest(e, 4, r.account_commitment.as_bytes())?;
            key(e, 5)?;
            enc!(e.array(r.items.len() as u64));
            for item in &r.items {
                enc!(e.map(9));
                uint(e, 1, item.index.into())?;
                digest(e, 2, item.request_id.as_bytes())?;
                digest(e, 3, item.pczt())?;
                digest(e, 4, item.request_digest.as_bytes())?;
                digest(e, 5, item.review_hash.as_bytes())?;
                digest(e, 6, item.effect_hash.as_bytes())?;
                uint(e, 7, item.recipient_zat)?;
                uint(e, 8, item.fee_zat)?;
                uint(e, 9, item.total_debit_zat)?;
            }
            uint(e, 6, r.total_recipient_zat)?;
            uint(e, 7, r.total_fee_zat)?;
            uint(e, 8, r.total_debit_zat)?;
            digest(e, 9, r.batch_digest.as_bytes())?;
        }
        Message::IndependentBatchResponse(r) => {
            start(
                e,
                5 + u64::from(r.software_version.is_some()),
                BATCH_RESPONSE_VERSION,
            )?;
            digest(e, 2, r.batch_id.as_bytes())?;
            digest(e, 3, r.account_commitment.as_bytes())?;
            digest(e, 4, r.batch_digest.as_bytes())?;
            key(e, 5)?;
            enc!(e.array(r.items.len() as u64));
            for item in &r.items {
                enc!(e.map(6));
                uint(e, 1, item.index.into())?;
                digest(e, 2, item.effect_hash.as_bytes())?;
                digest(e, 3, item.response.request_id.as_bytes())?;
                digest(e, 4, item.response.request_digest.as_bytes())?;
                digest(e, 5, item.response.review_hash.as_bytes())?;
                key(e, 6)?;
                signatures(e, &item.response.signatures)?;
            }
            encode_software_version(e, r.software_version)?;
        }
        Message::SigningRoundRequest(r) => {
            start(
                e,
                8 + u64::from(r.manifest.is_some()) + u64::from(r.expected_prefix_digest.is_some()),
                ROUND_REQUEST_VERSION,
            )?;
            digest(e, 2, r.operation_id.as_bytes())?;
            uint(e, 3, r.network as u64)?;
            digest(e, 4, r.account_commitment.as_bytes())?;
            digest(e, 5, r.manifest_digest.as_bytes())?;
            if let Some(manifest) = &r.manifest {
                digest(e, 6, &manifest.encode()?)?;
            }
            uint(e, 7, r.round_index.into())?;
            if let Some(prefix) = r.expected_prefix_digest {
                digest(e, 8, prefix.as_bytes())?;
            }
            key(e, 9)?;
            enc!(e.array(r.children.len() as u64));
            for child in &r.children {
                enc!(e.map(4));
                uint(e, 1, child.global_ordinal.into())?;
                digest(e, 2, child.request.request_id.as_bytes())?;
                digest(e, 3, child.request.pczt())?;
                digest(e, 4, child.request.request_digest.as_bytes())?;
            }
            digest(e, 10, r.round_digest.as_bytes())?;
        }
        Message::SigningRoundResponse(r) => {
            start(e, 10, ROUND_RESPONSE_VERSION)?;
            digest(e, 2, r.operation_id.as_bytes())?;
            uint(e, 3, r.network as u64)?;
            digest(e, 4, r.account_commitment.as_bytes())?;
            digest(e, 5, r.manifest_digest.as_bytes())?;
            uint(e, 6, r.round_index.into())?;
            digest(e, 7, r.round_digest.as_bytes())?;
            digest(e, 8, r.aggregate_review_hash.as_bytes())?;
            digest(e, 9, r.accepted_prefix_digest.as_bytes())?;
            key(e, 10)?;
            enc!(e.array(r.children.len() as u64));
            for child in &r.children {
                enc!(e.map(5));
                uint(e, 1, child.global_ordinal.into())?;
                digest(e, 2, child.response.request_id.as_bytes())?;
                digest(e, 3, child.response.request_digest.as_bytes())?;
                digest(e, 4, child.response.review_hash.as_bytes())?;
                key(e, 5)?;
                signatures(e, &child.response.signatures)?;
            }
        }
    }
    Ok(())
}

pub(crate) fn decode(kind: UrMessageType, body: &[u8]) -> Result<Message, Error> {
    if body.is_empty() || body.len() > MAX_ENVELOPE_BYTES {
        return Err(Error::EnvelopeTooLarge(body.len()));
    }
    let schema = match kind {
        UrMessageType::Account => Schema::Account,
        UrMessageType::SignRequest => Schema::SignRequest,
        UrMessageType::SignResponse => Schema::SignResponse,
        UrMessageType::BatchRequest => Schema::BatchRequest,
        UrMessageType::BatchResponse => Schema::BatchResponse,
        UrMessageType::RoundRequest => Schema::RoundRequest,
        UrMessageType::RoundResponse => Schema::RoundResponse,
        UrMessageType::Unknown => return Err(Error::UnsupportedRequest),
    };
    let f = fields(body, schema)?;
    match kind {
        UrMessageType::Account => {
            version(&f, ACCOUNT_VERSION)?;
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
            if a.account_commitment.0 != fixed(&f, 6)? {
                return Err(Error::AccountCommitmentMismatch);
            }
            if let Some(value) = f.get(20) {
                a.software_version = Some(software(value)?);
            }
            if let Some(value) = f.get(21) {
                let name = Decoder::new(value).str().map_err(|_| Error::CborDecode)?;
                if name.len() > 64 {
                    return Err(Error::ResourceLimit);
                }
                a.display_name = Some(name.to_owned());
            }
            Ok(Message::AccountExport(a))
        }
        UrMessageType::SignRequest => {
            version(&f, SIGN_REQUEST_VERSION)?;
            let r = SigningRequest::new(
                RequestId(fixed(&f, 2)?),
                NetworkId::try_from(small(&f, 3)?)?,
                AccountCommitment(fixed(&f, 4)?),
                bytes(&f, 5)?.to_vec(),
            )?;
            if r.request_digest.0 != fixed(&f, 6)? {
                return Err(Error::RequestDigestMismatch);
            }
            Ok(Message::SigningRequest(r))
        }
        UrMessageType::SignResponse => {
            version(&f, SIGN_RESPONSE_VERSION)?;
            Ok(Message::SigningResponse(
                SigningResponse::new(
                    RequestId(fixed(&f, 2)?),
                    AccountCommitment(fixed(&f, 3)?),
                    RequestDigest(fixed(&f, 4)?),
                    ReviewHash(fixed(&f, 5)?),
                    read_signatures(f.require(6)?)?,
                )?
                .with_software_version(metadata_version(&f)?),
            ))
        }
        UrMessageType::BatchRequest => {
            version(&f, BATCH_REQUEST_VERSION)?;
            let network = NetworkId::try_from(small(&f, 3)?)?;
            let account = AccountCommitment(fixed(&f, 4)?);
            let mut items = Vec::new();
            for raw in array_values(f.require(5)?, MAX_INDEPENDENT_BATCH_ITEMS)? {
                let item = fields(raw, Schema::BatchItem)?;
                let value = IndependentBatchRequestItem::new(
                    index(&item, 1)?,
                    RequestId(fixed(&item, 2)?),
                    network,
                    account,
                    bytes(&item, 3)?.to_vec(),
                    ReviewHash(fixed(&item, 5)?),
                    EffectHash(fixed(&item, 6)?),
                    number(&item, 7)?,
                    number(&item, 8)?,
                    number(&item, 9)?,
                )?;
                if value.request_digest.0 != fixed(&item, 4)? {
                    return Err(Error::RequestDigestMismatch);
                }
                items.push(value);
            }
            let value =
                IndependentBatchRequest::new(BatchId(fixed(&f, 2)?), network, account, items)?;
            if value.total_recipient_zat != number(&f, 6)?
                || value.total_fee_zat != number(&f, 7)?
                || value.total_debit_zat != number(&f, 8)?
            {
                return Err(Error::BatchAmountMismatch);
            }
            if value.batch_digest.0 != fixed(&f, 9)? {
                return Err(Error::BatchDigestMismatch);
            }
            Ok(Message::IndependentBatchRequest(value))
        }
        UrMessageType::BatchResponse => {
            version(&f, BATCH_RESPONSE_VERSION)?;
            let account = AccountCommitment(fixed(&f, 3)?);
            let mut items = Vec::new();
            for raw in array_values(f.require(5)?, MAX_INDEPENDENT_BATCH_ITEMS)? {
                let item = fields(raw, Schema::BatchResponseItem)?;
                items.push(IndependentBatchResponseItem {
                    index: index(&item, 1)?,
                    effect_hash: EffectHash(fixed(&item, 2)?),
                    response: SigningResponse::new(
                        RequestId(fixed(&item, 3)?),
                        account,
                        RequestDigest(fixed(&item, 4)?),
                        ReviewHash(fixed(&item, 5)?),
                        read_signatures(item.require(6)?)?,
                    )?,
                });
            }
            let value = IndependentBatchResponse {
                batch_id: BatchId(fixed(&f, 2)?),
                account_commitment: account,
                batch_digest: BatchDigest(fixed(&f, 4)?),
                items,
                software_version: metadata_version(&f)?,
            };
            validate_batch_response_structure(&value)?;
            Ok(Message::IndependentBatchResponse(value))
        }
        UrMessageType::RoundRequest => {
            version(&f, ROUND_REQUEST_VERSION)?;
            let network = NetworkId::try_from(small(&f, 3)?)?;
            let account = AccountCommitment(fixed(&f, 4)?);
            let manifest = f
                .get(6)
                .map(|raw| {
                    Decoder::new(raw)
                        .bytes()
                        .map_err(|_| Error::CborDecode)
                        .and_then(LogicalSigningManifest::decode)
                })
                .transpose()?;
            let prefix = f
                .get(8)
                .map(|raw| {
                    Decoder::new(raw)
                        .bytes()
                        .map_err(|_| Error::CborDecode)
                        .and_then(|v| {
                            v.try_into()
                                .map(AcceptedPrefixDigest::new)
                                .map_err(|_| Error::InvalidFixedLength { expected: 32 })
                        })
                })
                .transpose()?;
            let mut children = Vec::new();
            for raw in array_values(f.require(9)?, MAX_SIGNING_ROUND_MEMBERS)? {
                let item = fields(raw, Schema::RoundChild)?;
                let request = SigningRequest::new(
                    RequestId(fixed(&item, 2)?),
                    network,
                    account,
                    bytes(&item, 3)?.to_vec(),
                )?;
                if request.request_digest.0 != fixed(&item, 4)? {
                    return Err(Error::RequestDigestMismatch);
                }
                children.push(SigningRoundRequestChild::new(index(&item, 1)?, request));
            }
            let value = SigningRoundRequest::from_parts(
                LogicalOperationId::new(fixed(&f, 2)?),
                network,
                account,
                LogicalManifestDigest::new(fixed(&f, 5)?),
                manifest,
                index(&f, 7)?,
                prefix,
                children,
            )?;
            if value.round_digest.as_bytes() != &fixed::<32>(&f, 10)? {
                return Err(Error::InvalidSigningRound("round digest"));
            }
            value.validate_against_embedded_manifest()?;
            Ok(Message::SigningRoundRequest(Box::new(value)))
        }
        UrMessageType::RoundResponse => {
            version(&f, ROUND_RESPONSE_VERSION)?;
            let account = AccountCommitment(fixed(&f, 4)?);
            let mut children = Vec::new();
            for raw in array_values(f.require(10)?, MAX_SIGNING_ROUND_MEMBERS)? {
                let item = fields(raw, Schema::RoundResponseChild)?;
                children.push(SigningRoundResponseItem::new(
                    index(&item, 1)?,
                    SigningResponse::new(
                        RequestId(fixed(&item, 2)?),
                        account,
                        RequestDigest(fixed(&item, 3)?),
                        ReviewHash(fixed(&item, 4)?),
                        read_signatures(item.require(5)?)?,
                    )?,
                ));
            }
            let value = SigningRoundResponse {
                operation_id: LogicalOperationId::new(fixed(&f, 2)?),
                network: NetworkId::try_from(small(&f, 3)?)?,
                account_commitment: account,
                manifest_digest: LogicalManifestDigest::new(fixed(&f, 5)?),
                round_index: index(&f, 6)?,
                round_digest: SigningRoundDigest::new(fixed(&f, 7)?),
                aggregate_review_hash: ReviewHash(fixed(&f, 8)?),
                accepted_prefix_digest: AcceptedPrefixDigest::new(fixed(&f, 9)?),
                children,
                software_version: metadata_version(&f)?,
            };
            crate::signing_round::validate_response_shape(&value)?;
            Ok(Message::SigningRoundResponse(Box::new(value)))
        }
        UrMessageType::Unknown => Err(Error::UnsupportedRequest),
    }
}
