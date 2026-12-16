//! Validation of original deterministic CBOR, including skipped information.

use crate::Error;

#[derive(Clone, Copy)]
pub(crate) enum Schema {
    Account,
    RoundRequest,
    RoundResponse,
    RoundChild,
    PqRequest,
    PqResponse,
}
impl Schema {
    /// Schemas that admit only their defined keys, with no information keys.
    const fn is_closed(self) -> bool {
        matches!(self, Self::RoundChild | Self::PqRequest | Self::PqResponse)
    }
    fn accepts_authority_key(self, key: u8) -> bool {
        match self {
            Self::RoundRequest => matches!(key, 2 | 3 | 4 | 9),
            Self::RoundResponse => matches!(key, 2 | 3 | 4 | 7 | 8 | 10 | 11),
            _ => key <= self.last_key(),
        }
    }
    fn last_key(self) -> u8 {
        match self {
            Self::Account => 6,
            Self::RoundRequest => 10,
            Self::RoundResponse => 11,
            Self::RoundChild => 4,
            Self::PqRequest => 6,
            Self::PqResponse => 5,
        }
    }
    fn child(self, key: u8) -> Option<Self> {
        match (self, key) {
            (Self::RoundRequest, 9) => Some(Self::RoundChild),
            _ => None,
        }
    }
}

pub(crate) struct Fields<'a>(Vec<(u8, &'a [u8])>);
impl<'a> Fields<'a> {
    pub fn get(&self, key: u8) -> Option<&'a [u8]> {
        self.0
            .iter()
            .find_map(|(k, value)| (*k == key).then_some(*value))
    }
    pub fn require(&self, key: u8) -> Result<&'a [u8], Error> {
        self.get(key).ok_or(Error::CborShape)
    }
}

pub(crate) fn fields(bytes: &[u8], schema: Schema) -> Result<Fields<'_>, Error> {
    let mut reader = Reader { bytes, at: 0 };
    let result = reader.protocol_map(schema, 1)?;
    if reader.at != bytes.len() {
        return Err(Error::TrailingCbor);
    }
    Ok(result)
}

struct Reader<'a> {
    bytes: &'a [u8],
    at: usize,
}
impl<'a> Reader<'a> {
    fn take(&mut self, len: usize) -> Result<&'a [u8], Error> {
        let end = self.at.checked_add(len).ok_or(Error::ResourceLimit)?;
        let bytes = self.bytes.get(self.at..end).ok_or(Error::CborDecode)?;
        self.at = end;
        Ok(bytes)
    }
    fn head(&mut self) -> Result<(u8, u64, u8), Error> {
        let first = self.take(1)?[0];
        let major = first >> 5;
        let ai = first & 31;
        let value = match ai {
            0..=23 => u64::from(ai),
            24 => u64::from(self.take(1)?[0]),
            25 => u64::from(u16::from_be_bytes(
                self.take(2)?.try_into().map_err(|_| Error::CborDecode)?,
            )),
            26 => u64::from(u32::from_be_bytes(
                self.take(4)?.try_into().map_err(|_| Error::CborDecode)?,
            )),
            27 => u64::from_be_bytes(self.take(8)?.try_into().map_err(|_| Error::CborDecode)?),
            31 => return Err(Error::IndefiniteCbor),
            _ => return Err(Error::CborShape),
        };
        if major != 7
            && ((ai == 24 && value < 24)
                || (ai == 25 && value <= 255)
                || (ai == 26 && value <= 65535)
                || (ai == 27 && value <= u64::from(u32::MAX)))
        {
            return Err(Error::NonCanonicalCbor);
        }
        Ok((major, value, ai))
    }
    fn count(value: u64) -> Result<usize, Error> {
        let value = usize::try_from(value).map_err(|_| Error::ResourceLimit)?;
        if value > 64 {
            return Err(Error::ResourceLimit);
        }
        Ok(value)
    }
    // Only the two outer member arrays may exceed the generic container cap.
    // Even a one-byte PCZT takes 76 bytes per member. A single signature
    // and its containing array cost at least 70 bytes.
    fn member_count(&self, len: u64, minimum: usize) -> Result<usize, Error> {
        let count = usize::try_from(len).map_err(|_| Error::ResourceLimit)?;
        if count > crate::signing_limits().members || count > (self.bytes.len() - self.at) / minimum
        {
            return Err(Error::ResourceLimit);
        }
        Ok(count)
    }
    fn protocol_map(&mut self, schema: Schema, depth: u8) -> Result<Fields<'a>, Error> {
        if depth > 8 {
            return Err(Error::ResourceLimit);
        }
        let (major, len, _) = self.head()?;
        if major != 5 {
            return Err(Error::CborShape);
        }
        let len = Self::count(len)?;
        let mut result = Vec::with_capacity(len);
        let mut previous = None;
        for _ in 0..len {
            let (major, key, _) = self.head()?;
            if major != 0 || key > 255 {
                return Err(Error::CborShape);
            }
            let key = key as u8;
            if previous.is_some_and(|p| p >= key) {
                return Err(Error::NonCanonicalCbor);
            }
            previous = Some(key);
            if (matches!(schema, Schema::Account) && !matches!(key,2..=6|21|23|24))
                || key == 0
                || key >= 64
                || (!schema.accepts_authority_key(key) && key < 20)
                // Closed schemas have no information keys.
                || (key >= 20 && schema.is_closed())
                || (key == 1
                    && matches!(
                        schema,
                        Schema::Account
                            | Schema::RoundRequest
                            | Schema::RoundResponse
                            | Schema::PqRequest
                            | Schema::PqResponse
                    ))
                || (key == 20
                    && matches!(
                        schema,
                        Schema::Account
                            | Schema::RoundResponse
                    ))
            {
                return Err(Error::CborShape);
            }
            let start = self.at;
            if matches!(schema, Schema::RoundResponse) && key == 10 {
                let (major, len, _) = self.head()?;
                if major != 4 {
                    return Err(Error::CborShape);
                }
                let count = self.member_count(len, 70)?;
                for _ in 0..count {
                    self.value(depth + 2, false)?;
                }
            } else if let Some(child) = schema.child(key) {
                let (major, len, _) = self.head()?;
                if major != 4 {
                    return Err(Error::CborShape);
                }
                if depth + 1 > 8 {
                    return Err(Error::ResourceLimit);
                }
                let count = self.member_count(len, 76)?;
                for _ in 0..count {
                    self.protocol_map(child, depth + 2)?;
                }
            } else {
                self.value(depth + 1, key >= 20)?;
            }
            result.push((key, &self.bytes[start..self.at]));
        }
        Ok(Fields(result))
    }
    fn value(&mut self, depth: u8, information: bool) -> Result<(), Error> {
        let (major, value, ai) = self.head()?;
        match major {
            0 | 1 => (),
            2 | 3 => {
                let len = usize::try_from(value).map_err(|_| Error::ResourceLimit)?;
                if information && len > 1024 {
                    return Err(Error::ResourceLimit);
                }
                let bytes = self.take(len)?;
                if major == 3 {
                    std::str::from_utf8(bytes).map_err(|_| Error::CborDecode)?;
                }
            }
            4 => {
                if depth > 8 {
                    return Err(Error::ResourceLimit);
                }
                for _ in 0..Self::count(value)? {
                    self.value(depth + 1, information)?;
                }
            }
            5 => {
                if depth > 8 {
                    return Err(Error::ResourceLimit);
                }
                let mut previous: Option<&[u8]> = None;
                for _ in 0..Self::count(value)? {
                    let start = self.at;
                    self.value(depth + 1, information)?;
                    let key = &self.bytes[start..self.at];
                    if previous.is_some_and(|p| (p.len(), p) >= (key.len(), key)) {
                        return Err(Error::NonCanonicalCbor);
                    }
                    previous = Some(key);
                    self.value(depth + 1, information)?;
                }
            }
            6 => {
                if depth > 8 {
                    return Err(Error::ResourceLimit);
                }
                self.value(depth + 1, information)?;
            }
            7 => match ai {
                0..=23 => (),
                24 if value >= 32 => (),
                25 => {
                    let bits = value as u16;
                    if bits & 0x7c00 == 0x7c00 && bits & 0x03ff != 0 && bits != 0x7e00 {
                        return Err(Error::NonCanonicalCbor);
                    }
                }
                26 => {
                    let value = f64::from(f32::from_bits(value as u32));
                    if half_exact(value) {
                        return Err(Error::NonCanonicalCbor);
                    }
                }
                27 => {
                    let value = f64::from_bits(value);
                    if value.is_nan() || (value as f32) as f64 == value {
                        return Err(Error::NonCanonicalCbor);
                    }
                }
                _ => return Err(Error::CborShape),
            },
            _ => return Err(Error::CborShape),
        }
        Ok(())
    }
}
fn half_exact(value: f64) -> bool {
    if !value.is_finite() || value == 0.0 {
        return true;
    }
    let value = value.abs();
    if value > 65504.0 || value < 2f64.powi(-24) {
        return false;
    }
    if value < 2f64.powi(-14) {
        return (value / 2f64.powi(-24)).fract() == 0.0;
    }
    let exponent = ((value.to_bits() >> 52) & 2047) as i32 - 1023;
    (value / 2f64.powi(exponent - 10)).fract() == 0.0
}

#[cfg(test)]
mod information_key_tests {
    use super::*;

    // `{21: 0}`: a single information key with an unsigned value.
    const INFORMATION_ONLY: [u8; 3] = [0xa1, 0x15, 0x00];

    #[test]
    fn child_maps_reject_information_keys() {
        assert!(matches!(
            fields(&INFORMATION_ONLY, Schema::RoundChild),
            Err(Error::CborShape)
        ));
    }

    #[test]
    fn top_level_bodies_still_admit_information_keys() {
        for schema in [Schema::RoundRequest, Schema::RoundResponse] {
            assert!(fields(&INFORMATION_ONLY, schema).is_ok());
        }
    }
}
