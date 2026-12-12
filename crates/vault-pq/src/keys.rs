//! Derivation of the public keys and the address a wallet receives at.
//!
//! A wallet cannot derive these keys from viewing data. They come from the same
//! signer and policy as [`crate::sign`], so a coin paid to one can be spent.

use std::ops::Range;

use secrecy::{ExposeSecret as _, SecretVec};
use vault_protocol::{
    NetworkId,
    pq_keys::{
        ACCOUNT_QR_PQ_KEYS, AccountPqKeys, PQ_PROFILE_REGULAR, PQ_PUBLIC_KEY_BYTES,
        PQ_SCHEME_BONSAI,
    },
};
use zakura_pq_keys::{PqKeyIndex, PqKeyOrigin, PqKeyPolicy, PqKeyScope, PqSigner as _};
use zcash_address::unified::{PqReceiver, PqScheme, pq_lookup};
use zcash_protocol::consensus::NetworkType;
use zip32::{AccountId, fingerprint::SeedFingerprint};

use crate::{PqAccount, PqError, commitment, signer};

/// The origin of the account's post-quantum key `index`: Testnet, account 0, the first
/// key policy and the external scope. Every key the crate exports, claims or proves is
/// one of these.
pub(crate) fn origin(index: PqKeyIndex) -> PqKeyOrigin {
    PqKeyOrigin {
        network: NetworkType::Test,
        account: AccountId::ZERO,
        policy: PqKeyPolicy::first_slice(),
        scope: PqKeyScope::External,
        index,
    }
}

/// A seed whose fingerprint is the one the account names. Every key of the account is
/// derived through it.
pub(crate) struct OwnSeed<'a>(&'a SecretVec<u8>);

impl<'a> OwnSeed<'a> {
    pub(crate) fn new(seed: &'a SecretVec<u8>, account: &PqAccount) -> Result<Self, PqError> {
        let fingerprint =
            SeedFingerprint::from_seed(seed.expose_secret()).ok_or(PqError::Signing)?;
        if fingerprint.to_bytes() != account.seed_fingerprint {
            return Err(PqError::KeyOrigin);
        }
        Ok(Self(seed))
    }

    /// The public keys of the account's keys in `range`.
    pub(crate) fn public_keys(
        &self,
        range: Range<PqKeyIndex>,
    ) -> Result<Vec<[u8; PQ_PUBLIC_KEY_BYTES]>, PqError> {
        let first = origin(range.start);
        let keys = signer(self.0)?
            .keygen_public(first.account, first.policy, range)
            .map_err(|_| PqError::Signing)?;
        Ok(keys.iter().map(|key| key.public_key).collect())
    }

    /// What a coin paid to the account's key `index` commits to.
    pub(crate) fn commitment(&self, index: PqKeyIndex) -> Result<[u8; 32], PqError> {
        let keys = self.public_keys(index..index.saturating_add(1))?;
        commitment(keys.first().ok_or(PqError::Signing)?)
    }
}

/// The Testnet address of the account's first post-quantum key, the only key that
/// upstream issues to an account. Signing re-derives the key in the same way, so a
/// coin paid to this address can be spent.
pub fn receive_address(seed: &[u8], account: &PqAccount) -> Result<String, PqError> {
    if account.network != NetworkId::Testnet {
        return Err(PqError::WrongNetwork);
    }
    let seed = SecretVec::new(seed.to_vec());
    let commitment = OwnSeed::new(&seed, account)?.commitment(PqKeyIndex::ZERO)?;
    Ok(pq_lookup::encode(
        NetworkType::Test,
        PqReceiver::new(PqScheme::Bonsai, commitment),
    ))
}

/// Keys 0 and 1 of the account, for an account QR to carry. Testnet only, as for
/// every other key.
pub fn account_keys(seed: &[u8], account: &PqAccount) -> Result<AccountPqKeys, PqError> {
    if account.network != NetworkId::Testnet {
        return Err(PqError::WrongNetwork);
    }
    let policy = PqKeyPolicy::first_slice();
    if (policy.scheme.code(), policy.profile.code()) != (PQ_SCHEME_BONSAI, PQ_PROFILE_REGULAR) {
        return Err(PqError::Signing);
    }
    let end = PqKeyIndex::new(u32::from(ACCOUNT_QR_PQ_KEYS)).ok_or(PqError::Malformed)?;
    let seed = SecretVec::new(seed.to_vec());
    AccountPqKeys::new(OwnSeed::new(&seed, account)?.public_keys(PqKeyIndex::ZERO..end)?)
        .map_err(|_| PqError::Signing)
}
