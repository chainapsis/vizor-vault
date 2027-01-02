//! Closed, ordered message schemas from body.proto. Encoding and decoding
//! operate on typed values directly. Decoders validate before admitting them.
use super::{INVALID, Reader, Result, Writer};
use crate::{
    AccountCommitment, AccountExport, ActionSignature, Error, Message, MessageKind, NetworkId,
    PoolId, RequestFormat, RequestId, ReviewHash, SaplingProofKeyScope, ScopedSaplingProofKey,
    SeedFingerprint, SigningRequest,
    logical_manifest::LogicalOperationId,
    pq_keys::{
        AccountPqKeys, MAX_PQ_KEYS, PQ_PROFILE_REGULAR, PQ_PUBLIC_KEY_BYTES, PQ_SCHEME_BONSAI,
        SHIELDED_PQ_SCHEME, ShieldedPqKeys,
    },
    signing_limits,
    signing_round::{
        ShieldedAuthorization, SigningRoundDigest, SigningRoundRequest, SigningRoundRequestChild,
        SigningRoundResponse, SigningRoundResponseItem,
    },
};
use zeroize::{Zeroize, Zeroizing};

pub(crate) fn pq_keys(w: &mut Writer<'_>, keys: &AccountPqKeys) -> Result<()> {
    w.number(1, keys.scheme().into())?;
    w.number(2, keys.profile().into())?;
    w.number(3, keys.start_index())?;
    for key in keys.public_keys() {
        w.bytes(4, key)?;
    }
    Ok(())
}

pub(crate) fn account(w: &mut Writer<'_>, a: &AccountExport) -> Result<()> {
    w.number(2, a.network as u32)?;
    w.number(3, a.account_index)?;
    w.bytes(4, a.seed_fingerprint.as_bytes())?;
    w.bytes(5, a.canonical_ufvk.as_bytes())?;
    w.bytes(6, a.account_commitment.as_bytes())?;
    if let Some(name) = &a.display_name {
        w.bytes(21, name.as_bytes())?;
    }
    if let Some(keys) = &a.pq_keys {
        w.nested(23, |w| pq_keys(w, keys))?;
        w.bytes(24, keys.binding_signature().ok_or(INVALID)?)?;
    }
    if let Some(keys) = &a.shielded_pq_keys {
        w.nested(25, |w| {
            w.number(1, SHIELDED_PQ_SCHEME.into())?;
            w.bytes(2, &keys.public_key)?;
            w.bytes(3, &keys.trapdoor_secret[..])?;
            w.bytes(4, &keys.binding_signature)
        })?;
    }
    Ok(())
}

pub(crate) fn request(w: &mut Writer<'_>, r: &SigningRoundRequest) -> Result<()> {
    w.bytes(2, r.operation_id.as_bytes())?;
    w.number(3, r.network as u32)?;
    w.bytes(4, r.account_commitment.as_bytes())?;
    for child in &r.children {
        w.nested(9, |w| {
            w.number(1, child.ordinal)?;
            w.bytes(2, child.request.request_id.as_bytes())?;
            w.bytes(3, child.request.body())?;
            w.bytes(4, child.request.request_digest.as_bytes())?;
            w.number(5, child.request.format() as u32)
        })?;
    }
    Ok(())
}

pub(crate) fn response(w: &mut Writer<'_>, r: &SigningRoundResponse) -> Result<()> {
    w.bytes(2, r.operation_id.as_bytes())?;
    w.number(3, r.network as u32)?;
    w.bytes(4, r.account_commitment.as_bytes())?;
    w.bytes(7, r.round_digest.as_bytes())?;
    w.bytes(8, r.aggregate_review_hash.as_bytes())?;
    for member in &r.children {
        w.nested(10, |w| {
            match member.authorization() {
                Some(ShieldedAuthorization::PqShielded(bytes)) => return w.bytes(4, bytes),
                Some(ShieldedAuthorization::KeySwitch(bytes)) => return w.bytes(5, bytes),
                None => {}
            }
            let sigs = member.signatures();
            w.nested(1, |w| sigs.iter().try_for_each(|s| w.varint(s.pool as u64)))?;
            w.nested(2, |w| {
                sigs.iter()
                    .try_for_each(|s| w.varint(s.action_index.into()))
            })?;
            sigs.iter().try_for_each(|s| w.bytes(3, &s.signature))
        })?;
    }
    for key in &r.sapling_proof_keys {
        w.nested(11, |w| {
            w.number(1, key.scope() as u32)?;
            w.bytes(2, key.key_bytes())
        })?;
    }
    Ok(())
}

fn narrow(n: u32) -> Result<u8> {
    n.try_into().map_err(|_| INVALID)
}

fn read_pq(mut r: Reader<'_>) -> Result<AccountPqKeys> {
    if r.number(1)? != u32::from(PQ_SCHEME_BONSAI)
        || r.number(2)? != u32::from(PQ_PROFILE_REGULAR)
        || r.number(3)? != 0
    {
        return Err(INVALID);
    }
    let entries = r.repeated(4, MAX_PQ_KEYS)?;
    r.finish()?;
    let mut keys = Zeroizing::new(Vec::<[u8; PQ_PUBLIC_KEY_BYTES]>::with_capacity(
        entries.len(),
    ));
    for key in entries {
        keys.push(key.try_into().map_err(|_| Error::InvalidFixedLength {
            expected: PQ_PUBLIC_KEY_BYTES,
        })?);
    }
    AccountPqKeys::new(std::mem::take(&mut *keys))
}

fn read_account(mut r: Reader<'_>) -> Result<AccountExport> {
    let mut a = AccountExport::new(
        NetworkId::try_from(narrow(r.number(2)?)?)?,
        r.number(3)?,
        SeedFingerprint::new(r.fixed(4)?),
        r.string(5)?.to_owned(),
    )?;
    let checked = (|| {
        if a.account_commitment.as_bytes() != &r.fixed(6)? {
            return Err(Error::AccountCommitmentMismatch);
        }
        if r.has_bytes(21)? {
            let name = r.string(21)?;
            if name.len() > 64 {
                return Err(Error::ResourceLimit);
            }
            a.display_name = Some(name.to_owned());
        }
        if r.has_bytes(23)? {
            a.pq_keys =
                Some(read_pq(Reader::new(r.bytes(23)?))?.with_binding_signature(r.fixed(24)?));
        }
        if r.has_bytes(25)? {
            let mut keys = Reader::new(r.bytes(25)?);
            if keys.number(1)? != u32::from(SHIELDED_PQ_SCHEME) {
                return Err(INVALID);
            }
            a.shielded_pq_keys = Some(Box::new(ShieldedPqKeys {
                public_key: keys.fixed(2)?,
                trapdoor_secret: Zeroizing::new(keys.fixed(3)?),
                binding_signature: keys.fixed(4)?,
            }));
            keys.finish()?;
        }
        r.finish()
    })();
    if let Err(err) = checked {
        a.canonical_ufvk.zeroize();
        #[cfg(test)]
        crate::record_ufvk_temp_cleanup(a.canonical_ufvk.is_empty());
        return Err(err);
    }
    Ok(a)
}

fn read_signatures(mut r: Reader<'_>, total: &mut usize) -> Result<Vec<ActionSignature>> {
    let mut pools = Reader::new(r.bytes(1)?);
    let mut indices = Reader::new(r.bytes(2)?);
    let signatures = r.repeated(3, crate::MAX_ACTION_SIGNATURES)?;
    r.finish()?;
    *total += signatures.len();
    if *total > signing_limits::SIGNATURES {
        return Err(Error::ActionSignatureCount(*total));
    }
    let mut result = Vec::new();
    result
        .try_reserve_exact(signatures.len())
        .map_err(|_| Error::ResourceLimit)?;
    for raw in signatures {
        let pool = PoolId::try_from(u8::try_from(pools.varint()?).map_err(|_| INVALID)?)?;
        let action_index = u32::try_from(indices.varint()?).map_err(|_| INVALID)?;
        if raw.len() != pool.signature_bytes() {
            return Err(Error::InvalidFixedLength {
                expected: pool.signature_bytes(),
            });
        }
        result.push(ActionSignature {
            pool,
            action_index,
            signature: raw.into(),
        });
    }
    pools.finish()?;
    indices.finish()?;
    crate::validate_action_signatures(&result)?;
    Ok(result)
}

/// Pending PQ state is local and never accepted from the sender.
pub(crate) fn decode_pending(kind: MessageKind, body: &[u8], pending_pq: bool) -> Result<Message> {
    decode(kind, Input::Borrowed(body), pending_pq)
}

pub(crate) fn decode_frame(kind: MessageKind, bytes: Zeroizing<Vec<u8>>) -> Result<Message> {
    decode(kind, Input::Frame(bytes), false)
}

enum Input<'a> {
    Borrowed(&'a [u8]),
    Frame(Zeroizing<Vec<u8>>),
}

fn decode(kind: MessageKind, input: Input<'_>, pending_pq: bool) -> Result<Message> {
    let body = match &input {
        Input::Borrowed(bytes) => *bytes,
        Input::Frame(bytes) => bytes.as_slice(),
    };
    if kind == MessageKind::Unknown {
        return Err(Error::UnsupportedRequest);
    }
    let limits = if pending_pq {
        kind.codec_limits()
    } else {
        kind.admission()
    };
    if body.is_empty() || body.len() > limits.envelope_bytes {
        return Err(Error::EnvelopeTooLarge(body.len()));
    }
    let mut r = Reader::new(body);
    if kind == MessageKind::Account {
        if body.len() > crate::MAX_ACCOUNT_BODY_BYTES {
            return Err(Error::ResourceLimit);
        }
        return read_account(r).map(Message::AccountExport);
    }
    let operation_id = LogicalOperationId::new(r.fixed(2)?);
    let network = NetworkId::try_from(narrow(r.number(3)?)?)?;
    let account_commitment = AccountCommitment::new(r.fixed(4)?);
    if kind == MessageKind::RoundRequest {
        let mut items = [(0, &[][..]); signing_limits::MEMBERS];
        let mut count = 0;
        while r.has_bytes(9)? {
            let slot = items.get_mut(count).ok_or(Error::ResourceLimit)?;
            let item = r.bytes(9)?;
            *slot = (body.len() - r.0.len(), item);
            count += 1;
        }
        r.finish()?;
        // An assembled body is uniquely owned. Keep its allocation for the
        // largest child instead of also allocating that child's body. Public
        // borrowed decoders continue copying every payload.
        let mut children = Vec::new();
        children
            .try_reserve_exact(count)
            .map_err(|_| Error::ResourceLimit)?;
        let largest = items[..count]
            .iter()
            .enumerate()
            .max_by_key(|(_, (_, bytes))| bytes.len())
            .map(|(i, _)| i);
        let mut transfer = None;
        let mut total = 0usize;
        for (index, &(end, item)) in items[..count].iter().enumerate() {
            let mut c = Reader::new(item);
            let ordinal = c.number(1)?;
            let id = RequestId::new(c.fixed(2)?);
            let payload = c.bytes(3)?;
            let payload_end = end - c.0.len();
            let claimed = c.fixed::<32>(4)?;
            let format = RequestFormat::try_from(c.number(5)?)?;
            c.finish()?;
            format.validate(payload)?;
            total += payload.len();
            if total > crate::MAX_SIGNING_TOTAL_PCZT_BYTES {
                return Err(Error::ResourceLimit);
            }
            if matches!(&input, Input::Frame(_)) && Some(index) == largest {
                let range = payload_end - payload.len()..payload_end;
                let digest =
                    crate::compute_body_digest(id, network, account_commitment, format, payload)?;
                if &claimed != digest.as_bytes() {
                    return Err(Error::RequestDigestMismatch);
                }
                transfer = Some((index, range, ordinal, id, digest, format));
                continue;
            }
            let request = SigningRequest::with_format(
                id,
                network,
                account_commitment,
                format,
                crate::sensitive::copy_bytes(payload)?,
            )?;
            if &claimed != request.request_digest.as_bytes() {
                return Err(Error::RequestDigestMismatch);
            }
            children.push(SigningRoundRequestChild::new(ordinal, request));
        }
        if let (
            Input::Frame(mut bytes),
            Some((index, range, ordinal, request_id, request_digest, format)),
        ) = (input, transfer)
        {
            let len = range.len();
            bytes.copy_within(range, 0);
            // A later into_pczt() transfers the allocation to another owner.
            // Wipe the discarded envelope, including copies of the other children.
            bytes[len..].zeroize();
            bytes.truncate(len);
            let request = SigningRequest {
                request_id,
                network,
                account_commitment,
                format,
                body: std::mem::take(&mut *bytes),
                request_digest,
            };
            children.insert(index, SigningRoundRequestChild::new(ordinal, request));
        }
        let request =
            SigningRoundRequest::new(operation_id, network, account_commitment, children)?;
        return Ok(Message::SigningRoundRequest(Box::new(request)));
    }
    let round_digest = SigningRoundDigest::new(r.fixed(7)?);
    let aggregate_review_hash = ReviewHash::new(r.fixed(8)?);
    let items = r.repeated(10, signing_limits::MEMBERS)?;
    let mut total = 0;
    let mut children = Vec::new();
    children
        .try_reserve_exact(items.len())
        .map_err(|_| Error::ResourceLimit)?;
    for item in items {
        let mut member = Reader::new(item);
        let child = if member.has_bytes(4)? {
            let signature = member.bytes(4)?;
            member.finish()?;
            SigningRoundResponseItem::pq_shielded(crate::sensitive::copy_bytes(signature)?)?
        } else if member.has_bytes(5)? {
            let proof = member.bytes(5)?;
            member.finish()?;
            SigningRoundResponseItem::key_switch(crate::sensitive::copy_bytes(proof)?)?
        } else {
            SigningRoundResponseItem::new(read_signatures(member, &mut total)?)
        };
        children.push(child);
    }
    let mut sapling_proof_keys = Vec::new();
    for item in r.repeated(11, 2)? {
        let mut p = Reader::new(item);
        let scope = SaplingProofKeyScope::try_from(narrow(p.number(1)?)?)?;
        sapling_proof_keys.push(ScopedSaplingProofKey::from_bytes(scope, p.bytes(2)?)?);
        p.finish()?;
    }
    r.finish()?;
    let response = SigningRoundResponse {
        pending_pq,
        operation_id,
        network,
        account_commitment,
        round_digest,
        aggregate_review_hash,
        children,
        sapling_proof_keys,
    };
    crate::signing_round::validate_response_shape(&response)?;
    Ok(Message::SigningRoundResponse(Box::new(response)))
}
