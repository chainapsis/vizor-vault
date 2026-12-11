//! Review and derivation of the public keys and the address a wallet receives at.
//!
//! A wallet cannot derive these keys from viewing data. They come from the same
//! signer and policy as [`crate::sign`], so a coin paid to one can be spent.

use secrecy::{ExposeSecret as _, SecretVec};
use sha2::{Digest as _, Sha256};
use vault_protocol::{
    NetworkId, ReviewHash, SeedFingerprint,
    pq_keys::{
        ACCOUNT_QR_PQ_KEYS, AccountPqKeys, PQ_PROFILE_REGULAR, PQ_PUBLIC_KEY_BYTES,
        PQ_SCHEME_BONSAI, PqKeysRequest, PqKeysResponse,
    },
};
use zakura_pq_keys::{PqKeyIndex, PqKeyOrigin, PqKeyPolicy, PqKeyScope, PqProvisioningSigner as _};
use zcash_address::unified::{PqReceiver, PqScheme, pq_lookup};
use zcash_protocol::consensus::NetworkType;
use zip32::AccountId;

use crate::{PqAccount, PqError, admit, owned_commitment, signer};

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

const REVIEW_DOMAIN: &[u8] = b"zcash-offline-signer/pq-keys-review/v1\0";

/// Checks a request without the seed. The hash commits to the whole request and
/// to the seed and key policy that will answer it.
pub fn review_keys(account: PqAccount, request: &PqKeysRequest) -> Result<ReviewHash, PqError> {
    admit(&account, request.network(), request.account_commitment())?;
    let policy = PqKeyPolicy::first_slice();
    let mut hash = Sha256::new();
    hash.update(REVIEW_DOMAIN);
    hash.update(request.request_digest().as_bytes());
    hash.update(account.seed_fingerprint);
    hash.update([policy.scheme.code(), policy.profile.code()]);
    Ok(ReviewHash::new(hash.finalize().into()))
}

/// Repeats every check, requires the result to be the approved review, then
/// derives the public keys.
pub fn derive_keys(
    seed: &[u8],
    account: PqAccount,
    request: &PqKeysRequest,
    approved: ReviewHash,
) -> Result<PqKeysResponse, PqError> {
    if review_keys(account, request)? != approved {
        return Err(PqError::ReviewChanged);
    }
    let policy = PqKeyPolicy::first_slice();
    PqKeysResponse::new(
        request,
        SeedFingerprint::new(account.seed_fingerprint),
        policy.scheme.code(),
        policy.profile.code(),
        public_keys(seed, &account, request.start_index(), request.count())?,
    )
    .map_err(|_| PqError::Signing)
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
