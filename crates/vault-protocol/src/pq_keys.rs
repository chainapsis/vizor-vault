//! Experimental post-quantum public keys that an account QR may carry.
//!
//! A wallet cannot derive these keys from viewing data, so the account QR carries
//! the first ones for it to receive at.

use minicbor::Decoder;
use sha2::{Digest, Sha256};
use zeroize::{Zeroize, Zeroizing};

use crate::{
    Error,
    map_codec::{key, start, uint},
};

/// Most public keys an account QR may carry. An upstream wallet stores at most
/// this many at once.
pub const MAX_PQ_KEYS: usize = 10;
/// Exact length of one Bonsai public key.
pub const PQ_PUBLIC_KEY_BYTES: usize = 40;
/// The Bonsai signature scheme, as the key derivation numbers it.
pub const PQ_SCHEME_BONSAI: u8 = 1;
/// The regular key profile, as the key derivation numbers it.
pub const PQ_PROFILE_REGULAR: u8 = 0;
/// The key an account QR carries when it carries any: index 0 only, per the
/// ZIP 333 initial `[0, 1)` single-key restriction.
///
/// [`MAX_PQ_KEYS`] remains `10` for decoder schema extensibility; enabling
/// additional indices or scope 1 requires a future `vv-account` version bump.
pub const ACCOUNT_QR_PQ_KEYS: u8 = 1;

fn check_count(count: usize) -> Result<(), Error> {
    if count == 0 || count > MAX_PQ_KEYS {
        return Err(Error::CborShape);
    }
    Ok(())
}

/// Public keys `0..count` of the account, which an account QR may carry as its
/// information key 23 so that a wallet can receive at them. The keys are not part
/// of the account ID.
///
/// The value is `{1: scheme u8, 2: profile u8, 3: start_index u32,
/// 4: [public_key b40]}`. Only Bonsai, the regular profile and start index 0 are
/// valid.
#[derive(Clone, PartialEq, Eq)]
pub struct AccountPqKeys {
    public_keys: Vec<[u8; PQ_PUBLIC_KEY_BYTES]>,
    binding_signature: Option<Box<Zeroizing<[u8; 64]>>>,
}

// Keys identify receiving addresses, so they stay out of diagnostic output.
impl std::fmt::Debug for AccountPqKeys {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("AccountPqKeys")
            .field("count", &self.public_keys.len())
            .finish_non_exhaustive()
    }
}

impl Drop for AccountPqKeys {
    fn drop(&mut self) {
        self.public_keys.zeroize();
    }
}

impl AccountPqKeys {
    /// Keys `0..public_keys.len()` in index order, 1 to [`MAX_PQ_KEYS`] of them.
    pub fn new(public_keys: Vec<[u8; PQ_PUBLIC_KEY_BYTES]>) -> Result<Self, Error> {
        let mut keys = Self {
            public_keys,
            binding_signature: None,
        };
        if let Err(error) = check_count(keys.public_keys.len()) {
            keys.public_keys.zeroize();
            return Err(error);
        }
        Ok(keys)
    }

    /// Digest of this exact ordered key list and the selected account. The
    /// canonical value is streamed directly into SHA-256, excluding field tags.
    pub fn binding_digest(&self, commitment: &crate::AccountCommitment) -> Result<[u8; 32], Error> {
        struct Writer(Sha256);
        impl minicbor::encode::Write for Writer {
            type Error = core::convert::Infallible;
            fn write_all(&mut self, bytes: &[u8]) -> Result<(), Self::Error> {
                self.0.update(bytes);
                Ok(())
            }
        }
        let mut writer = Writer(Sha256::new());
        writer.0.update(b"VizorVault/PQKeys/v1");
        writer.0.update(commitment.as_bytes());
        self.encode_value(&mut minicbor::Encoder::new(&mut writer))?;
        Ok(writer.0.finalize().into())
    }

    /// Attaches the compact signature for transport. This does not verify it.
    pub fn with_binding_signature(mut self, signature: [u8; 64]) -> Self {
        self.binding_signature = Some(Box::new(Zeroizing::new(signature)));
        self
    }

    /// Before admitting keys, verify low-S ECDSA over binding_digest with
    /// the trusted account's transparent external child 0/0.
    pub fn binding_signature(&self) -> Option<&[u8; 64]> {
        self.binding_signature
            .as_deref()
            .map(std::ops::Deref::deref)
    }

    pub const fn scheme(&self) -> u8 {
        PQ_SCHEME_BONSAI
    }

    pub const fn profile(&self) -> u8 {
        PQ_PROFILE_REGULAR
    }

    pub const fn start_index(&self) -> u32 {
        0
    }

    pub fn public_keys(&self) -> &[[u8; PQ_PUBLIC_KEY_BYTES]] {
        &self.public_keys
    }

    pub(crate) fn encode_value<W: minicbor::encode::Write>(
        &self,
        e: &mut minicbor::Encoder<W>,
    ) -> Result<(), Error> {
        start(e, 4)?;
        uint(e, 1, self.scheme().into())?;
        uint(e, 2, self.profile().into())?;
        uint(e, 3, self.start_index().into())?;
        key(e, 4)?;
        e.array(self.public_keys.len() as u64)
            .map_err(|_| Error::CborEncode)?;
        for public_key in &self.public_keys {
            e.bytes(public_key).map_err(|_| Error::CborEncode)?;
        }
        Ok(())
    }

    /// Reads exactly the documented value. The caller has already checked that it
    /// is canonical CBOR within the information bounds.
    pub(crate) fn decode_value(raw: &[u8]) -> Result<Self, Error> {
        let mut d = Decoder::new(raw);
        if d.map().map_err(|_| Error::CborDecode)? != Some(4) {
            return Err(Error::CborShape);
        }
        for (field, value) in [
            (1, PQ_SCHEME_BONSAI.into()),
            (2, PQ_PROFILE_REGULAR.into()),
            (3, 0),
        ] {
            expect_key(&mut d, field)?;
            if d.u32().map_err(|_| Error::CborDecode)? != value {
                return Err(Error::CborShape);
            }
        }
        expect_key(&mut d, 4)?;
        let count = d
            .array()
            .map_err(|_| Error::CborDecode)?
            .ok_or(Error::IndefiniteCbor)?;
        if count > MAX_PQ_KEYS as u64 {
            return Err(Error::ResourceLimit);
        }
        check_count(count as usize)?;
        // One allocation for the bounded count, so no superseded copy is left behind.
        let mut keys = Self {
            public_keys: Vec::with_capacity(count as usize),
            binding_signature: None,
        };
        for _ in 0..count {
            let key = d
                .bytes()
                .map_err(|_| Error::CborDecode)?
                .try_into()
                .map_err(|_| Error::InvalidFixedLength {
                    expected: PQ_PUBLIC_KEY_BYTES,
                })?;
            keys.public_keys.push(key);
        }
        if d.position() != raw.len() {
            return Err(Error::CborShape);
        }
        Ok(keys)
    }
}

fn expect_key(d: &mut Decoder<'_>, expected: u8) -> Result<(), Error> {
    if d.u8().map_err(|_| Error::CborDecode)? != expected {
        return Err(Error::CborShape);
    }
    Ok(())
}
