//! Derivation of the public keys and the address a wallet receives at.
//!
//! A wallet cannot derive these keys from viewing data. They come from the same
//! signer and policy as [`crate::sign`], so a coin paid to one can be spent.

use secrecy::{ExposeSecret as _, SecretVec};
use vault_protocol::{
    NetworkId,
    pq_keys::{
        ACCOUNT_QR_PQ_KEYS, AccountPqKeys, PQ_PROFILE_REGULAR, PQ_PUBLIC_KEY_BYTES,
        PQ_SCHEME_BONSAI,
    },
};
use zakura_pq_keys::{PqKeyIndex, PqKeyOrigin, PqKeyPolicy, PqKeyScope, PqProvisioningSigner as _};
use zcash_address::unified::{PqReceiver, PqScheme, pq_lookup};
use zcash_protocol::consensus::NetworkType;
use zip32::AccountId;

use crate::{PqAccount, PqError, owned_commitment, signer};

/// The Testnet address of the account's first post-quantum key, the only key that
/// upstream issues to an account. Signing re-derives the key in the same way, so a
/// coin paid to this address can be spent.
pub fn receive_address(seed: &[u8], account: &PqAccount) -> Result<String, PqError> {
    if account.network != NetworkId::Testnet {
        return Err(PqError::WrongNetwork);
    }
    let seed = SecretVec::new(seed.to_vec());
    let fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(seed.expose_secret())
        .ok_or(PqError::Signing)?;
    if fingerprint.to_bytes() != account.seed_fingerprint {
        return Err(PqError::KeyOrigin);
    }
    let first = PqKeyOrigin {
        network: NetworkType::Test,
        account: AccountId::ZERO,
        policy: PqKeyPolicy::first_slice(),
        scope: PqKeyScope::External,
        index: PqKeyIndex::ZERO,
    };
    let commitment = owned_commitment(&seed, &first)?;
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
    AccountPqKeys::new(public_keys(seed, account, 0, ACCOUNT_QR_PQ_KEYS)?)
        .map_err(|_| PqError::Signing)
}

/// Public keys `start..start + count` of account 0 under the first key policy, from
/// the seed whose fingerprint the account names. Every export of keys derives here.
fn public_keys(
    seed: &[u8],
    account: &PqAccount,
    start: u32,
    count: u8,
) -> Result<Vec<[u8; PQ_PUBLIC_KEY_BYTES]>, PqError> {
    let index = |value| PqKeyIndex::new(value).ok_or(PqError::Malformed);
    // Callers keep the range at or below the last index, so neither bound saturates.
    let range = index(start)?..index(start + u32::from(count))?;
    let seed = SecretVec::new(seed.to_vec());
    let (fingerprint, keys) = signer(&seed)?
        .provision_keys(AccountId::ZERO, PqKeyPolicy::first_slice(), range)
        .map_err(|_| PqError::Signing)?;
    if fingerprint.to_bytes() != account.seed_fingerprint {
        return Err(PqError::KeyOrigin);
    }
    Ok(keys.iter().map(|key| key.public_key).collect())
}
