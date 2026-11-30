//! Validation of original deterministic CBOR, including skipped information.

use crate::Error;

#[derive(Clone, Copy)]
pub(crate) enum Schema {
    Account,
    SignRequest,
    SignResponse,
    BatchRequest,
    BatchResponse,
    RoundRequest,
    RoundResponse,
    BatchItem,
    BatchResponseItem,
    RoundChild,
}
impl Schema {
    const fn is_child(self) -> bool {
        matches!(
            self,
            Self::BatchItem | Self::BatchResponseItem | Self::RoundChild
        )
    }
    fn last_key(self) -> u8 {
        match self {
            Self::Account | Self::SignRequest | Self::SignResponse | Self::BatchResponseItem => 6,
            Self::BatchRequest | Self::BatchItem => 9,
            Self::BatchResponse => 5,
            Self::RoundRequest => 10,
            Self::RoundResponse => 11,
            Self::RoundChild => 4,
        }
    }
    fn child(self, key: u8) -> Option<Self> {
        match (self, key) {
            (Self::BatchRequest, 5) => Some(Self::BatchItem),
            (Self::BatchResponse, 5) => Some(Self::BatchResponseItem),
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
            if key == 0
                || key >= 64
                || (key > schema.last_key() && key < 20)
                // Information keys exist only on top-level message bodies.
                || (key >= 20 && schema.is_child())
                || (key == 1
                    && matches!(
                        schema,
                        Schema::Account
                            | Schema::SignRequest
                            | Schema::SignResponse
                            | Schema::BatchRequest
                            | Schema::BatchResponse
                            | Schema::RoundRequest
                            | Schema::RoundResponse
                    ))
                || (key == 20
                    && matches!(
                        schema,
                        Schema::Account
                            | Schema::SignResponse
                            | Schema::BatchResponse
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
                let count = Self::count(len)?;
                if count > crate::MAX_SIGNING_ROUND_MEMBERS {
                    return Err(Error::ResourceLimit);
                }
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
                let count = Self::count(len)?;
                let limit = match child {
                    Schema::BatchItem | Schema::BatchResponseItem => {
                        crate::MAX_INDEPENDENT_BATCH_ITEMS
                    }
                    Schema::RoundChild => crate::MAX_SIGNING_ROUND_MEMBERS,
                    _ => return Err(Error::CborShape),
                };
                if count > limit {
                    return Err(Error::ResourceLimit);
                }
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
        for schema in [
            Schema::BatchItem,
            Schema::BatchResponseItem,
            Schema::RoundChild,
        ] {
            assert!(matches!(
                fields(&INFORMATION_ONLY, schema),
                Err(Error::CborShape)
            ));
        }
    }

    #[test]
    fn top_level_bodies_still_admit_information_keys() {
        for schema in [
            Schema::SignRequest,
            Schema::RoundRequest,
            Schema::RoundResponse,
        ] {
            assert!(fields(&INFORMATION_ONLY, schema).is_ok());
        }
    }
}
