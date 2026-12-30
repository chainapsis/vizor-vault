//! Closed, bounded candidate grammar. No unknown-field skip or recursive
//! traversal. Canonical re-encoding checks all integer and length widths.

use super::{Error, Profile, Projection, Result};
use vizor_vault_protocol::protobuf::{self, Reader, Writer};
use vizor_vault_protocol::{
    NetworkId,
    pq_keys::{AccountPqKeys, MAX_PQ_KEYS},
};

const BODY_LIMIT: usize = 2048;
const NAME_LIMIT: usize = 64;
const PROFILE: u32 = 1;
const ADDRESS_POLICY: u32 = 1;

impl From<vizor_vault_protocol::Error> for Error {
    fn from(error: vizor_vault_protocol::Error) -> Self {
        match error {
            vizor_vault_protocol::Error::EnvelopeTooLarge(_) => Self::Limit,
            _ => Self::Format,
        }
    }
}
impl Profile {
    fn components(
        &self,
        e: &mut Writer<'_>,
    ) -> std::result::Result<(), vizor_vault_protocol::Error> {
        e.nested(5, |w| {
            w.number(2, PROFILE)?;
            w.bytes(3, &self.orchard)?;
            w.bytes(4, &self.transparent)?;
            w.bytes(5, &self.external)?;
            w.bytes(6, &self.internal)?;
            w.number(7, ADDRESS_POLICY)
        })
    }
    pub fn identity_input(&self) -> Result<Vec<u8>> {
        Ok(protobuf::encode(BODY_LIMIT, |e| {
            e.number(2, self.network as u32)?;
            self.components(e)
        })?
        .to_vec())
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
    let id = p.profile.commitment()?;
    let signed = keys
        .map(|k| {
            k.binding_signature()
                .map(|sig| (k, sig))
                .ok_or(Error::Binding)
        })
        .transpose()?;
    Ok(protobuf::encode(BODY_LIMIT, |e| {
        e.number(2, p.profile.network as u32)?;
        e.bytes(4, &p.fingerprint)?;
        p.profile.components(e)?;
        e.bytes(6, id.as_bytes())?;
        if let Some(name) = name {
            e.bytes(21, name.as_bytes())?;
        }
        if let Some((k, sig)) = signed {
            e.nested(23, |w| {
                w.number(1, k.scheme().into())?;
                w.number(2, k.profile().into())?;
                w.number(3, k.start_index())?;
                for key in k.public_keys() {
                    w.bytes(4, key)?;
                }
                Ok(())
            })?;
            e.bytes(24, sig)?;
        }
        Ok(())
    })?
    .to_vec())
}
fn read_profile(mut d: Reader<'_>, network: NetworkId) -> Result<Profile> {
    if d.number(2)? != PROFILE {
        return Err(Error::Format);
    }
    let profile = Profile {
        network,
        orchard: d.fixed(3)?,
        transparent: d.fixed(4)?,
        external: d.fixed(5)?,
        internal: d.fixed(6)?,
    };
    if d.number(7)? != ADDRESS_POLICY {
        return Err(Error::Format);
    }
    d.finish()?;
    Ok(profile)
}
fn read_pq(d: &mut Reader<'_>) -> Result<AccountPqKeys> {
    let mut r = Reader::new(d.bytes(23)?);
    if r.number(1)? != 1 || r.number(2)? != 0 || r.number(3)? != 0 {
        return Err(Error::Format);
    }
    let keys = r
        .repeated(4, MAX_PQ_KEYS)?
        .into_iter()
        .map(|b| b.try_into().map_err(|_| Error::Format))
        .collect::<Result<Vec<_>>>()?;
    r.finish()?;
    Ok(AccountPqKeys::new(keys)
        .map_err(|_| Error::Format)?
        .with_binding_signature(d.fixed(24)?))
}

pub(super) fn decode(frame: &[u8]) -> Result<(Projection, Option<&str>, Option<AccountPqKeys>)> {
    if frame.len() > BODY_LIMIT {
        return Err(Error::Limit);
    }
    let mut d = Reader::new(frame);
    let network = match d.number(2)? {
        1 => NetworkId::Mainnet,
        2 => NetworkId::Testnet,
        _ => return Err(Error::Format),
    };
    let fingerprint = d.fixed(4)?;
    let profile = read_profile(Reader::new(d.bytes(5)?), network)?;
    if &d.fixed::<32>(6)? != profile.commitment()?.as_bytes() {
        return Err(Error::Commitment);
    }
    let name = if d.has_bytes(21)? {
        Some(d.string(21)?)
    } else {
        None
    };
    let keys = if d.has_bytes(23)? {
        Some(read_pq(&mut d)?)
    } else {
        None
    };
    d.finish()?;
    let projection = Projection {
        profile,
        fingerprint,
    };
    if encode(&projection, name, keys.as_ref())? != frame {
        return Err(Error::Format);
    }
    Ok((projection, name, keys))
}
