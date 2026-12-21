//! Closed, bounded candidate grammar. No unknown-field skip or recursive
//! traversal. Canonical re-encoding checks all integer and length widths.

use super::{Error, Profile, Projection, Result};
use minicbor::{Decoder, Encoder};
use vault_protocol::{
    NetworkId,
    pq_keys::{AccountPqKeys, MAX_PQ_KEYS},
};

const BODY_LIMIT: usize = 2048;
const NAME_LIMIT: usize = 64;
const PROFILE: u8 = 1;
const ADDRESS_POLICY: u8 = 1;

impl From<minicbor::decode::Error> for Error {
    fn from(_: minicbor::decode::Error) -> Self {
        Self::Format
    }
}

impl From<minicbor::encode::Error<std::convert::Infallible>> for Error {
    fn from(_: minicbor::encode::Error<std::convert::Infallible>) -> Self {
        Self::Format
    }
}

impl Profile {
    fn fields(&self, e: &mut Encoder<Vec<u8>>) -> Result<()> {
        e.u8(2)?.u8(self.network as u8)?.u8(3)?.u8(0)?;
        Ok(())
    }

    fn components(&self, e: &mut Encoder<Vec<u8>>) -> Result<()> {
        e.u8(5)?.map(6)?.u8(2)?.u8(PROFILE)?;
        e.u8(3)?.bytes(&self.orchard)?;
        e.u8(4)?.bytes(&self.transparent)?;
        e.u8(5)?.bytes(&self.external)?;
        e.u8(6)?.bytes(&self.internal)?;
        e.u8(7)?.u8(ADDRESS_POLICY)?;
        Ok(())
    }

    pub fn identity_input(&self) -> Result<Vec<u8>> {
        let mut e = Encoder::new(Vec::new());
        e.map(3)?;
        self.fields(&mut e)?;
        self.components(&mut e)?;
        Ok(e.into_writer())
    }
}

pub(super) fn encode(
    p: &Projection,
    name: Option<&str>,
    keys: Option<&AccountPqKeys>,
) -> Result<Vec<u8>> {
    if name.is_some_and(|s| s.len() > NAME_LIMIT) {
        return Err(Error::Limit);
    }
    let mut e = Encoder::new(Vec::new());
    e.map(5 + u64::from(name.is_some()) + 2 * u64::from(keys.is_some()))?;
    p.profile.fields(&mut e)?;
    e.u8(4)?.bytes(&p.fingerprint)?;
    p.profile.components(&mut e)?;
    e.u8(6)?.bytes(p.profile.commitment()?.as_bytes())?;
    if let Some(name) = name {
        e.u8(21)?.str(name)?;
    }
    if let Some(keys) = keys {
        e.u8(23)?.map(4)?;
        e.u8(1)?.u8(keys.scheme())?.u8(2)?.u8(keys.profile())?;
        e.u8(3)?
            .u32(keys.start_index())?
            .u8(4)?
            .array(keys.public_keys().len() as u64)?;
        for key in keys.public_keys() {
            e.bytes(key)?;
        }
        e.u8(24)?
            .bytes(keys.binding_signature().ok_or(Error::Binding)?)?;
    }
    let bytes = e.into_writer();
    if bytes.len() > BODY_LIMIT {
        return Err(Error::Limit);
    }
    Ok(bytes)
}

fn expect(d: &mut Decoder<'_>, value: u8) -> Result<()> {
    if d.u8()? != value {
        return Err(Error::Format);
    }
    Ok(())
}

fn field<const N: usize>(d: &mut Decoder<'_>, tag: u8) -> Result<[u8; N]> {
    expect(d, tag)?;
    d.bytes()?.try_into().map_err(|_| Error::Format)
}

fn read_profile(d: &mut Decoder<'_>, network: NetworkId) -> Result<Profile> {
    expect(d, 5)?;
    if d.map()? != Some(6) {
        return Err(Error::Format);
    }
    expect(d, 2)?;
    expect(d, PROFILE)?;
    let profile = Profile {
        network,
        orchard: field(d, 3)?,
        transparent: field(d, 4)?,
        external: field(d, 5)?,
        internal: field(d, 6)?,
    };
    expect(d, 7)?;
    expect(d, ADDRESS_POLICY)?;
    Ok(profile)
}

fn read_pq(d: &mut Decoder<'_>) -> Result<AccountPqKeys> {
    expect(d, 23)?;
    if d.map()? != Some(4) {
        return Err(Error::Format);
    }
    for value in [1, 1, 2, 0, 3, 0, 4] {
        expect(d, value)?;
    }
    let count = d.array()?.ok_or(Error::Format)?;
    if !(1..=MAX_PQ_KEYS as u64).contains(&count) {
        return Err(Error::Limit);
    }
    let mut keys = Vec::with_capacity(count as usize);
    for _ in 0..count {
        keys.push(d.bytes()?.try_into().map_err(|_| Error::Format)?);
    }
    let signature = field(d, 24)?;
    Ok(AccountPqKeys::new(keys)
        .map_err(|_| Error::Format)?
        .with_binding_signature(signature))
}

pub(super) fn decode(frame: &[u8]) -> Result<(Projection, Option<&str>, Option<AccountPqKeys>)> {
    if frame.len() > BODY_LIMIT {
        return Err(Error::Limit);
    }
    let mut d = Decoder::new(frame);
    let count = d.map()?.ok_or(Error::Format)?;
    // Of the three optional fields, 23 and 24 always appear together.
    let (named, quantum) = match count {
        5 => (false, false),
        6 => (true, false),
        7 => (false, true),
        8 => (true, true),
        _ => return Err(Error::Format),
    };
    expect(&mut d, 2)?;
    let network = match d.u8()? {
        1 => NetworkId::Mainnet,
        2 => NetworkId::Testnet,
        _ => return Err(Error::Format),
    };
    expect(&mut d, 3)?;
    expect(&mut d, 0)?;
    let fingerprint = field(&mut d, 4)?;
    let profile = read_profile(&mut d, network)?;
    let id = field::<32>(&mut d, 6)?;
    if &id != profile.commitment()?.as_bytes() {
        return Err(Error::Commitment);
    }
    let name = if named {
        expect(&mut d, 21)?;
        let value = d.str()?;
        if value.len() > NAME_LIMIT {
            return Err(Error::Limit);
        }
        Some(value)
    } else {
        None
    };
    let keys = if quantum {
        Some(read_pq(&mut d)?)
    } else {
        None
    };
    let projection = Projection {
        profile,
        fingerprint,
    };
    if d.position() != frame.len() || encode(&projection, name, keys.as_ref())? != frame {
        return Err(Error::Format);
    }
    Ok((projection, name, keys))
}
