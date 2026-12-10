//! Experimental request for post-quantum public keys, and its response.
//!
//! A wallet cannot derive these keys from viewing data, so it asks for a range of
//! them before it can make a receiving address. As in [`crate::pq_transparent`],
//! structural decoding grants no authority.

use minicbor::Decoder;
use zeroize::{Zeroize, Zeroizing};

use crate::{
    AccountCommitment, Error, NetworkId, ReassemblyLifetime, RequestDigest, RequestId,
    STANDARD_UR_ADMISSION, SeedFingerprint, UrFragmentEncoder, UrMessageType, domain_hash,
    map_cbor::{Schema, fields},
    map_codec::{array_values, digest, fixed, index, key, small, start, uint},
    pq_transparent::{PqTransparentReassembler, check_envelope, encode_exact},
};

/// Public keys in one request. An upstream wallet stores at most this many at once.
pub const MAX_PQ_KEYS: usize = 10;
/// Exact length of one Bonsai public key.
pub const PQ_PUBLIC_KEY_BYTES: usize = 40;
/// The first key index that no range may include.
pub const PQ_KEY_INDEX_END: u32 = (1 << 31) - 1;
/// The Bonsai signature scheme, as the key derivation numbers it.
pub const PQ_SCHEME_BONSAI: u8 = 1;
/// The regular key profile, as the key derivation numbers it.
pub const PQ_PROFILE_REGULAR: u8 = 0;
/// The keys an account QR carries when it carries any: indices 0 and 1.
pub const ACCOUNT_QR_PQ_KEYS: u8 = 2;

const REQUEST_DOMAIN: &[u8] = b"zcash-offline-signer/pq-keys-request/v1";

fn check_range(start_index: u32, count: usize) -> Result<(), Error> {
    let end = u64::from(start_index) + count as u64;
    if count == 0 || count > MAX_PQ_KEYS || end > u64::from(PQ_KEY_INDEX_END) {
        return Err(Error::CborShape);
    }
    Ok(())
}

/// Asks for the public keys of one range of indices.
#[derive(Clone, Copy, PartialEq, Eq)]
pub struct PqKeysRequest {
    request_id: RequestId,
    network: NetworkId,
    account_commitment: AccountCommitment,
    start_index: u32,
    count: u8,
    request_digest: RequestDigest,
}

// Correlatable bindings stay out of diagnostic output.
impl std::fmt::Debug for PqKeysRequest {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("PqKeysRequest")
            .field("network", &self.network)
            .finish_non_exhaustive()
    }
}

impl PqKeysRequest {
    pub fn new(
        request_id: RequestId,
        network: NetworkId,
        account_commitment: AccountCommitment,
        start_index: u32,
        count: u8,
    ) -> Result<Self, Error> {
        check_range(start_index, count.into())?;
        let preimage = encode_exact(|e| {
            (|| {
                e.array(5)?
                    .bytes(request_id.as_bytes())?
                    .u8(network as u8)?
                    .bytes(account_commitment.as_bytes())?
                    .u32(start_index)?
                    .u8(count)?;
                Ok(())
            })()
            .map_err(|_: minicbor::encode::Error<()>| Error::CborEncode)
        })?;
        Ok(Self {
            request_id,
            network,
            account_commitment,
            start_index,
            count,
            request_digest: RequestDigest::new(domain_hash(REQUEST_DOMAIN, &preimage)),
        })
    }

    pub const fn request_id(&self) -> RequestId {
        self.request_id
    }

    pub const fn network(&self) -> NetworkId {
        self.network
    }

    pub const fn account_commitment(&self) -> AccountCommitment {
        self.account_commitment
    }

    pub const fn start_index(&self) -> u32 {
        self.start_index
    }

    pub const fn count(&self) -> u8 {
        self.count
    }

    /// Binds every field of this request. Recomputed on decode, never carried.
    pub const fn request_digest(&self) -> RequestDigest {
        self.request_digest
    }

    pub fn encode(&self) -> Result<Zeroizing<Vec<u8>>, Error> {
        encode_exact(|e| {
            start(e, 5)?;
            digest(e, 2, self.request_id.as_bytes())?;
            uint(e, 3, self.network as u64)?;
            digest(e, 4, self.account_commitment.as_bytes())?;
            uint(e, 5, self.start_index.into())?;
            uint(e, 6, self.count.into())
        })
    }

    pub fn decode(body: &[u8]) -> Result<Self, Error> {
        check_envelope(body)?;
        let f = fields(body, Schema::PqKeysRequest)?;
        Self::new(
            RequestId::new(fixed(&f, 2)?),
            NetworkId::try_from(small(&f, 3)?)?,
            AccountCommitment::new(fixed(&f, 4)?),
            index(&f, 5)?,
            small(&f, 6)?,
        )
    }
}

/// The public keys of one range, in index order, and the seed they came from.
#[derive(Clone, PartialEq, Eq)]
pub struct PqKeysResponse {
    request_id: RequestId,
    request_digest: RequestDigest,
    network: NetworkId,
    account_commitment: AccountCommitment,
    seed_fingerprint: SeedFingerprint,
    scheme: u8,
    profile: u8,
    start_index: u32,
    public_keys: Vec<[u8; PQ_PUBLIC_KEY_BYTES]>,
}

// Keys identify receiving addresses, so they stay out of diagnostic output.
impl std::fmt::Debug for PqKeysResponse {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("PqKeysResponse")
            .field("network", &self.network)
            .finish_non_exhaustive()
    }
}

impl Drop for PqKeysResponse {
    fn drop(&mut self) {
        self.public_keys.zeroize();
    }
}

impl PqKeysResponse {
    pub fn new(
        request: &PqKeysRequest,
        seed_fingerprint: SeedFingerprint,
        scheme: u8,
        profile: u8,
        public_keys: Vec<[u8; PQ_PUBLIC_KEY_BYTES]>,
    ) -> Result<Self, Error> {
        if public_keys.len() != usize::from(request.count) {
            return Err(Error::CborShape);
        }
        Ok(Self {
            request_id: request.request_id,
            request_digest: request.request_digest,
            network: request.network,
            account_commitment: request.account_commitment,
            seed_fingerprint,
            scheme,
            profile,
            start_index: request.start_index,
            public_keys,
        })
    }

    pub const fn request_id(&self) -> RequestId {
        self.request_id
    }

    pub const fn request_digest(&self) -> RequestDigest {
        self.request_digest
    }

    pub const fn network(&self) -> NetworkId {
        self.network
    }

    pub const fn account_commitment(&self) -> AccountCommitment {
        self.account_commitment
    }

    pub const fn seed_fingerprint(&self) -> SeedFingerprint {
        self.seed_fingerprint
    }

    /// The signature scheme of every key, as the key derivation numbers it.
    pub const fn scheme(&self) -> u8 {
        self.scheme
    }

    /// The key profile of every key, as the key derivation numbers it.
    pub const fn profile(&self) -> u8 {
        self.profile
    }

    pub const fn start_index(&self) -> u32 {
        self.start_index
    }

    pub fn public_keys(&self) -> &[[u8; PQ_PUBLIC_KEY_BYTES]] {
        &self.public_keys
    }

    pub fn verify_binding(&self, request: &PqKeysRequest) -> Result<(), Error> {
        if self.request_id != request.request_id
            || self.request_digest != request.request_digest
            || self.network != request.network
            || self.account_commitment != request.account_commitment
            || self.start_index != request.start_index
            || self.public_keys.len() != usize::from(request.count)
        {
            return Err(Error::RequestBindingMismatch);
        }
        Ok(())
    }

    pub fn encode(&self) -> Result<Zeroizing<Vec<u8>>, Error> {
        encode_exact(|e| {
            start(e, 9)?;
            digest(e, 2, self.request_id.as_bytes())?;
            digest(e, 3, self.request_digest.as_bytes())?;
            uint(e, 4, self.network as u64)?;
            digest(e, 5, self.account_commitment.as_bytes())?;
            digest(e, 6, self.seed_fingerprint.as_bytes())?;
            uint(e, 7, self.scheme.into())?;
            uint(e, 8, self.profile.into())?;
            uint(e, 9, self.start_index.into())?;
            key(e, 10)?;
            e.array(self.public_keys.len() as u64)
                .map_err(|_| Error::CborEncode)?;
            for public_key in &self.public_keys {
                e.bytes(public_key).map_err(|_| Error::CborEncode)?;
            }
            Ok(())
        })
    }

    pub fn decode(body: &[u8]) -> Result<Self, Error> {
        check_envelope(body)?;
        let f = fields(body, Schema::PqKeysResponse)?;
        let start_index = index(&f, 9)?;
        let values = array_values(f.require(10)?, MAX_PQ_KEYS)?;
        check_range(start_index, values.len())?;
        let public_keys = values
            .into_iter()
            .map(|raw| -> Result<[u8; PQ_PUBLIC_KEY_BYTES], Error> {
                Decoder::new(raw)
                    .bytes()
                    .map_err(|_| Error::CborDecode)?
                    .try_into()
                    .map_err(|_| Error::InvalidFixedLength {
                        expected: PQ_PUBLIC_KEY_BYTES,
                    })
            })
            .collect::<Result<_, Error>>()?;
        Ok(Self {
            request_id: RequestId::new(fixed(&f, 2)?),
            request_digest: RequestDigest::new(fixed(&f, 3)?),
            network: NetworkId::try_from(small(&f, 4)?)?,
            account_commitment: AccountCommitment::new(fixed(&f, 5)?),
            seed_fingerprint: SeedFingerprint::new(fixed(&f, 6)?),
            scheme: small(&f, 7)?,
            profile: small(&f, 8)?,
            start_index,
            public_keys,
        })
    }
}

/// Public keys `0..count` of the account, which an account QR may carry as its
/// information key 23 so that a wallet can receive at them without a separate
/// request. The keys are not part of the account ID.
///
/// The value is `{1: scheme u8, 2: profile u8, 3: start_index u32,
/// 4: [public_key b40]}`, the fields of a response to a request for keys. Only
/// Bonsai, the regular profile and start index 0 are valid.
#[derive(Clone, PartialEq, Eq)]
pub struct AccountPqKeys {
    public_keys: Vec<[u8; PQ_PUBLIC_KEY_BYTES]>,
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
        let mut keys = Self { public_keys };
        if let Err(error) = check_range(0, keys.public_keys.len()) {
            keys.public_keys.zeroize();
            return Err(error);
        }
        Ok(keys)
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
        check_range(0, count as usize)?;
        // One allocation for the bounded count, so no superseded copy is left behind.
        let mut keys = Self {
            public_keys: Vec::with_capacity(count as usize),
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

impl UrFragmentEncoder {
    pub fn for_pq_keys_request(
        request: &PqKeysRequest,
        fragment_data_bytes: usize,
    ) -> Result<Self, Error> {
        Self::from_public_envelope(
            std::mem::take(&mut *request.encode()?),
            fragment_data_bytes,
            STANDARD_UR_ADMISSION,
            UrMessageType::PqKeysRequest.as_str(),
        )
    }

    /// Emits exactly one primary cycle from zeroizing buffers, as for a signing round.
    pub fn for_pq_keys_response(
        response: &PqKeysResponse,
        fragment_data_bytes: usize,
    ) -> Result<Self, Error> {
        Self::from_sensitive_envelope(
            response.encode()?,
            fragment_data_bytes,
            UrMessageType::PqKeysResponse.as_str(),
        )
    }
}

impl PqTransparentReassembler<PqKeysRequest> {
    pub fn key_requests(lifetime: ReassemblyLifetime) -> Self {
        Self::new(
            lifetime,
            UrMessageType::PqKeysRequest,
            PqKeysRequest::decode,
        )
    }
}

impl PqTransparentReassembler<PqKeysResponse> {
    pub fn key_responses(lifetime: ReassemblyLifetime) -> Self {
        Self::new(
            lifetime,
            UrMessageType::PqKeysResponse,
            PqKeysResponse::decode,
        )
    }
}
