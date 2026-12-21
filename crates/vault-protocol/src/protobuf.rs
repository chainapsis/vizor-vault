//! Closed Protobuf wire bodies. The SDK's deterministic maps stay local to
//! transaction validation and hash binding. No serialized map travels in a
//! Protobuf field. The parser borrows every length-delimited value and writes
//! into a single exact-size zeroizing allocation.
use crate::{
    Error, MAX_ACTION_SIGNATURES, UrMessageType,
    map_cbor::{Schema, fields},
    map_codec::{array_values, bytes, digest, key, start, uint},
    pq_keys::{AccountPqKeys, MAX_PQ_KEYS},
    sensitive::{CountingWriter, SensitiveWriter},
    signing_limits,
};
use minicbor::{Decoder, Encoder, encode::Write};
use zeroize::Zeroizing;

type Result<T> = std::result::Result<T, Error>;
type Buffer = Zeroizing<Vec<u8>>;
type Sink<'a> = &'a mut dyn Write<Error = ()>;
const INVALID: Error = Error::InvalidUrFraming;

fn check_limit(kind: UrMessageType, len: usize) -> Result<()> {
    let limit = match kind {
        UrMessageType::Unknown => return Err(Error::UnsupportedRequest),
        UrMessageType::Account => 2048,
        _ => kind.codec_limits().envelope_bytes,
    };
    if len == 0 || len > limit {
        return Err(Error::EnvelopeTooLarge(len));
    }
    Ok(())
}

fn transcode(
    kind: UrMessageType,
    input: &[u8],
    emit: impl Fn(Sink<'_>) -> Result<()>,
) -> Result<Buffer> {
    check_limit(kind, input.len())?;
    let mut count = CountingWriter::default();
    emit(&mut count)?;
    check_limit(kind, count.len())?;
    let mut writer = SensitiveWriter::try_with_capacity(count.len())?;
    emit(&mut writer)?;
    writer.finish().map_err(|_| INVALID)
}

pub(crate) fn encode(kind: UrMessageType, cbor: &[u8]) -> Result<Buffer> {
    transcode(kind, cbor, |sink| write_body(kind, cbor, &mut Writer(sink)))
}

/// The caller applies the typed SDK decoder with the local pending request
/// policy before accepting the message. No pending state comes from the wire.
pub(crate) fn decode(kind: UrMessageType, proto: &[u8]) -> Result<Buffer> {
    transcode(kind, proto, |sink| {
        read_body(kind, Reader(proto), &mut Encoder::new(sink))
    })
}

struct Writer<'a>(Sink<'a>);
impl Writer<'_> {
    fn varint(&mut self, mut value: u32) -> Result<()> {
        while value >= 128 {
            self.0
                .write_all(&[(value as u8) | 128])
                .map_err(|_| INVALID)?;
            value >>= 7;
        }
        self.0.write_all(&[value as u8]).map_err(|_| INVALID)
    }

    fn number(&mut self, field: u32, value: u32) -> Result<()> {
        if value != 0 {
            self.varint(field << 3)?;
            self.varint(value)?;
        }
        Ok(())
    }

    fn header(&mut self, field: u32, len: usize) -> Result<()> {
        self.varint((field << 3) | 2)?;
        self.varint(u32::try_from(len).map_err(|_| Error::ResourceLimit)?)
    }

    fn bytes(&mut self, field: u32, data: &[u8]) -> Result<()> {
        self.header(field, data.len())?;
        self.0.write_all(data).map_err(|_| INVALID)
    }

    fn nested(&mut self, field: u32, emit: impl Fn(&mut Writer<'_>) -> Result<()>) -> Result<()> {
        let mut count = CountingWriter::default();
        emit(&mut Writer(&mut count))?;
        self.header(field, count.len())?;
        emit(self)
    }
}

fn number(bytes: &[u8]) -> Result<u32> {
    Decoder::new(bytes).u32().map_err(|_| Error::CborDecode)
}

fn text(bytes: &[u8]) -> Result<&[u8]> {
    Decoder::new(bytes)
        .str()
        .map(str::as_bytes)
        .map_err(|_| Error::CborDecode)
}

// Unknown information keys cannot be dropped silently on conversion.
fn map_len(bytes: &[u8], expected: u64) -> Result<()> {
    if Decoder::new(bytes).map().map_err(|_| Error::CborDecode)? != Some(expected) {
        return Err(Error::CborShape);
    }
    Ok(())
}

fn write_body(kind: UrMessageType, body: &[u8], w: &mut Writer<'_>) -> Result<()> {
    let schema = match kind {
        UrMessageType::Account => Schema::Account,
        UrMessageType::RoundRequest => Schema::RoundRequest,
        UrMessageType::RoundResponse => Schema::RoundResponse,
        UrMessageType::Unknown => return Err(Error::UnsupportedRequest),
    };
    let f = fields(body, schema)?;
    if kind == UrMessageType::Account {
        let name = f.get(21);
        let keys = f.get(23);
        map_len(
            body,
            5 + u64::from(name.is_some()) + 2 * u64::from(keys.is_some()),
        )?;
        w.number(2, number(f.require(2)?)?)?;
        w.number(3, number(f.require(3)?)?)?;
        w.bytes(4, bytes(&f, 4)?)?;
        w.bytes(5, text(f.require(5)?)?)?;
        w.bytes(6, bytes(&f, 6)?)?;
        if let Some(name) = name {
            w.bytes(21, text(name)?)?;
        }
        if let Some(keys) = keys {
            let keys = AccountPqKeys::decode_value(keys)?;
            w.nested(23, |w| {
                w.number(1, keys.scheme().into())?;
                w.number(2, keys.profile().into())?;
                w.number(3, keys.start_index())?;
                for public_key in keys.public_keys() {
                    w.bytes(4, public_key)?;
                }
                Ok(())
            })?;
            w.bytes(24, bytes(&f, 24)?)?;
        }
        return Ok(());
    }
    w.bytes(2, bytes(&f, 2)?)?;
    w.number(3, number(f.require(3)?)?)?;
    w.bytes(4, bytes(&f, 4)?)?;
    if kind == UrMessageType::RoundRequest {
        map_len(body, 4)?;
        for child in array_values(f.require(9)?, signing_limits::MEMBERS)? {
            map_len(child, 4)?;
            let child = fields(child, Schema::RoundChild)?;
            w.nested(9, |w| {
                w.number(1, number(child.require(1)?)?)?;
                for n in 2..=4 {
                    w.bytes(n.into(), bytes(&child, n)?)?;
                }
                Ok(())
            })?;
        }
    } else {
        map_len(body, 6 + u64::from(f.get(11).is_some()))?;
        w.bytes(7, bytes(&f, 7)?)?;
        w.bytes(8, bytes(&f, 8)?)?;
        for member in array_values(f.require(10)?, signing_limits::MEMBERS)? {
            let mut signatures = Vec::new();
            for entry in array_values(member, MAX_ACTION_SIGNATURES)? {
                let mut d = Decoder::new(entry);
                if d.array().map_err(|_| Error::CborDecode)? != Some(3) {
                    return Err(Error::CborShape);
                }
                signatures.push((
                    d.u32().map_err(|_| Error::CborDecode)?,
                    d.u32().map_err(|_| Error::CborDecode)?,
                    d.bytes().map_err(|_| Error::CborDecode)?,
                ));
            }
            w.nested(10, |w| {
                w.nested(1, |w| signatures.iter().try_for_each(|s| w.varint(s.0)))?;
                w.nested(2, |w| signatures.iter().try_for_each(|s| w.varint(s.1)))?;
                signatures.iter().try_for_each(|s| w.bytes(3, s.2))
            })?;
        }
        if let Some(proofs) = f.get(11) {
            for proof in array_values(proofs, 2)? {
                let mut d = Decoder::new(proof);
                if d.array().map_err(|_| Error::CborDecode)? != Some(2) {
                    return Err(Error::CborShape);
                }
                let scope = d.u32().map_err(|_| Error::CborDecode)?;
                let key = d.bytes().map_err(|_| Error::CborDecode)?;
                w.nested(11, |w| {
                    w.number(1, scope)?;
                    w.bytes(2, key)
                })?;
            }
        }
    }
    Ok(())
}

// Read a closed, ordered schema. A field is consumed only by its designated
// reader, so duplicates, reordered fields and unknown tags fail at the next
// required field or at finish(). No decoded length is used for allocation.
#[derive(Clone, Copy)]
struct Reader<'a>(&'a [u8]);
impl<'a> Reader<'a> {
    fn varint(&mut self) -> Result<u32> {
        let mut value = 0u32;
        for shift in (0..=28).step_by(7) {
            let (&byte, rest) = self.0.split_first().ok_or(INVALID)?;
            self.0 = rest;
            if (shift == 28 && byte > 15) || (shift > 0 && byte == 0) {
                return Err(INVALID);
            }
            value |= u32::from(byte & 127) << shift;
            if byte < 128 {
                return Ok(value);
            }
        }
        Err(INVALID)
    }

    fn has(&self, tag: u32) -> Result<bool> {
        let mut peek = *self;
        Ok(!self.0.is_empty() && peek.varint()? == tag)
    }

    fn number(&mut self, field: u32) -> Result<u32> {
        if !self.has(field << 3)? {
            return Ok(0);
        }
        self.varint()?;
        let value = self.varint()?;
        if value == 0 {
            return Err(INVALID);
        }
        Ok(value)
    }

    fn bytes(&mut self, field: u32) -> Result<&'a [u8]> {
        if self.varint()? != (field << 3) | 2 {
            return Err(INVALID);
        }
        let length = self.varint()? as usize;
        let (value, rest) = self.0.split_at_checked(length).ok_or(INVALID)?;
        self.0 = rest;
        Ok(value)
    }

    fn string(&mut self, field: u32) -> Result<&'a str> {
        std::str::from_utf8(self.bytes(field)?).map_err(|_| INVALID)
    }

    fn repeated(&mut self, field: u32, max: usize) -> Result<Vec<&'a [u8]>> {
        let mut items = Vec::new();
        while self.has((field << 3) | 2)? {
            if items.len() == max {
                return Err(Error::ResourceLimit);
            }
            items.push(self.bytes(field)?);
        }
        Ok(items)
    }

    fn finish(self) -> Result<()> {
        if self.0.is_empty() {
            Ok(())
        } else {
            Err(INVALID)
        }
    }
}

type MapWriter<'a> = Encoder<Sink<'a>>;

fn read_body(kind: UrMessageType, mut r: Reader<'_>, e: &mut MapWriter<'_>) -> Result<()> {
    if kind == UrMessageType::Account {
        return read_account(r, e);
    }
    let id = r.bytes(2)?;
    let network = r.number(3)?;
    let account = r.bytes(4)?;
    match kind {
        UrMessageType::RoundRequest => {
            start(e, 4)?;
            digest(e, 2, id)?;
            uint(e, 3, network.into())?;
            digest(e, 4, account)?;
            let children = r.repeated(9, signing_limits::MEMBERS)?;
            key(e, 9)?;
            e.array(children.len() as u64)
                .map_err(|_| Error::CborEncode)?;
            for child in children {
                let mut c = Reader(child);
                start(e, 4)?;
                uint(e, 1, c.number(1)?.into())?;
                for n in 2..=4 {
                    digest(e, n, c.bytes(n.into())?)?;
                }
                c.finish()?;
            }
        }
        UrMessageType::RoundResponse => {
            let round = r.bytes(7)?;
            let review = r.bytes(8)?;
            let members = r.repeated(10, signing_limits::MEMBERS)?;
            let proofs = r.repeated(11, 2)?;
            start(e, 6 + u64::from(!proofs.is_empty()))?;
            digest(e, 2, id)?;
            uint(e, 3, network.into())?;
            digest(e, 4, account)?;
            digest(e, 7, round)?;
            digest(e, 8, review)?;
            key(e, 10)?;
            e.array(members.len() as u64)
                .map_err(|_| Error::CborEncode)?;
            let mut total = 0;
            for member in members {
                let mut c = Reader(member);
                let mut pools = Reader(c.bytes(1)?);
                let mut actions = Reader(c.bytes(2)?);
                let signatures = c.repeated(3, MAX_ACTION_SIGNATURES)?;
                c.finish()?;
                total += signatures.len();
                if total > signing_limits::SIGNATURES {
                    return Err(Error::ActionSignatureCount(total));
                }
                if signatures.is_empty() {
                    return Err(INVALID);
                }
                e.array(signatures.len() as u64)
                    .map_err(|_| Error::CborEncode)?;
                for signature in signatures {
                    let pool = pools.varint()?;
                    let action = actions.varint()?;
                    e.array(3)
                        .and_then(|e| e.u32(pool))
                        .and_then(|e| e.u32(action))
                        .and_then(|e| e.bytes(signature))
                        .map_err(|_| Error::CborEncode)?;
                }
                pools.finish()?;
                actions.finish()?;
            }
            if !proofs.is_empty() {
                key(e, 11)?;
                e.array(proofs.len() as u64)
                    .map_err(|_| Error::CborEncode)?;
                for proof in proofs {
                    let mut c = Reader(proof);
                    let scope = c.number(1)?;
                    let bytes = c.bytes(2)?;
                    c.finish()?;
                    e.array(2)
                        .and_then(|e| e.u32(scope))
                        .and_then(|e| e.bytes(bytes))
                        .map_err(|_| Error::CborEncode)?;
                }
            }
        }
        _ => return Err(Error::UnsupportedRequest),
    }
    r.finish()
}

fn read_account(mut r: Reader<'_>, e: &mut MapWriter<'_>) -> Result<()> {
    let network = r.number(2)?;
    let index = r.number(3)?;
    let fingerprint = r.bytes(4)?;
    let ufvk = r.string(5)?;
    let commitment = r.bytes(6)?;
    let name = r.has((21 << 3) | 2)?.then(|| r.string(21)).transpose()?;
    let pq = r.has((23 << 3) | 2)?;
    start(e, 5 + u64::from(name.is_some()) + 2 * u64::from(pq))?;
    uint(e, 2, network.into())?;
    uint(e, 3, index.into())?;
    digest(e, 4, fingerprint)?;
    key(e, 5)?;
    e.str(ufvk).map_err(|_| Error::CborEncode)?;
    digest(e, 6, commitment)?;
    if let Some(name) = name {
        key(e, 21)?;
        e.str(name).map_err(|_| Error::CborEncode)?;
    }
    if pq {
        let mut c = Reader(r.bytes(23)?);
        key(e, 23)?;
        start(e, 4)?;
        for n in 1..=3 {
            uint(e, n, c.number(n.into())?.into())?;
        }
        let keys = c.repeated(4, MAX_PQ_KEYS)?;
        c.finish()?;
        key(e, 4)?;
        e.array(keys.len() as u64).map_err(|_| Error::CborEncode)?;
        for key_bytes in keys {
            e.bytes(key_bytes).map_err(|_| Error::CborEncode)?;
        }
        digest(e, 24, r.bytes(24)?)?;
    }
    r.finish()
}

#[cfg(test)]
mod tests;
