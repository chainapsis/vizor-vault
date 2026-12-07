//! Review and derivation of the public keys a wallet receives at.
//!
//! A wallet cannot derive these keys from viewing data. They come from the same
//! signer and policy as [`crate::sign`], so a coin paid to one can be spent.

use secrecy::SecretVec;
use sha2::{Digest as _, Sha256};
use vault_protocol::{
    ReviewHash, SeedFingerprint,
    pq_keys::{PqKeysRequest, PqKeysResponse},
};
use zakura_pq_keys::{PqKeyIndex, PqKeyPolicy, PqProvisioningSigner as _};
use zip32::AccountId;

use crate::{PqAccount, PqError, admit, signer};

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
    let index = |value| PqKeyIndex::new(value).ok_or(PqError::Malformed);
    // A request's range ends at or below the last index, so neither bound saturates.
    let start = request.start_index();
    let range = index(start)?..index(start + u32::from(request.count()))?;
    let policy = PqKeyPolicy::first_slice();
    let seed = SecretVec::new(seed.to_vec());
    let (fingerprint, keys) = signer(&seed)?
        .provision_keys(AccountId::ZERO, policy, range)
        .map_err(|_| PqError::Signing)?;
    if fingerprint.to_bytes() != account.seed_fingerprint {
        return Err(PqError::KeyOrigin);
    }
    PqKeysResponse::new(
        request,
        SeedFingerprint::new(account.seed_fingerprint),
        policy.scheme.code(),
        policy.profile.code(),
        keys.iter().map(|key| key.public_key).collect(),
    )
    .map_err(|_| PqError::Signing)
}
