//! Review and signing of one experimental post-quantum transparent payment.
//!
//! Testnet only. Upstream key derivation is provisional and NU8 has no
//! activation height, so Mainnet is refused on both the review and the signing
//! path, and no value of this crate describes Mainnet.
//!
//! Review and signing run the same checks over the same request bytes. A review
//! commits to the whole request; signing recomputes it and refuses any difference.

mod preflight;

use std::convert::Infallible;

use pczt::v3::Pczt;
use secrecy::{ExposeSecret as _, SecretVec};
use sha2::{Digest as _, Sha256};
use transparent::{
    address::TransparentAddress,
    pq::{ParameterSet, single_key},
};
use vault_protocol::{
    AccountCommitment, NetworkId, ReviewHash,
    pq_transparent::{PqInputSignature, PqTransparentRequest, PqTransparentResponse},
};
use zakura_pq_keys::{
    PQ_KEY_WINDOW, PQ_PUBLIC_KEY_BYTES, PqKeyIndex, PqKeyOrigin, PqKeyPolicy, PqSignRequest,
    PqSigner as _, SeedPqSigner,
};
use zcash_address::{
    ToAddress as _, ZcashAddress,
    unified::{PqReceiver, PqScheme, pq_lookup},
};
use zcash_primitives::transaction::{Transaction, pq::pczt::KeyOrigin};
use zcash_protocol::{
    consensus::{BlockHeight, BranchId, NetworkType, NetworkUpgrade, Parameters, TestNetwork},
    constants::{V7_TX_VERSION, V7_VERSION_GROUP_ID},
};
use zeroize::{Zeroize as _, Zeroizing};
use zip32::{AccountId, fingerprint::SeedFingerprint};

const REVIEW_DOMAIN: &[u8] = b"zcash-offline-signer/pq-transparent-review/v1\0";
/// The node's maximum transaction expiry height.
const MAX_EXPIRY_HEIGHT: u64 = 499_999_999;
/// The wallet sends this constant; upstream derivation no longer reads it.
const DERIVATION_VERSION: u8 = 1;

/// Why a request was refused. Carries no request data.
#[derive(Clone, Copy, Debug, PartialEq, Eq, thiserror::Error)]
pub enum PqError {
    #[error("post-quantum signing is available on Testnet only")]
    WrongNetwork,
    #[error("the request is for another account")]
    WrongAccount,
    #[error("the request is malformed")]
    Malformed,
    #[error("the request exceeds a resource limit")]
    ResourceLimit,
    #[error("the request contains something this signer does not review")]
    Unsupported,
    #[error("a request must spend exactly one post-quantum coin")]
    InputCount,
    #[error("the spent outpoint is null or duplicated")]
    Outpoint,
    #[error("the funding transaction does not contain the spent coin")]
    Funding,
    #[error("a key origin is missing or foreign")]
    KeyOrigin,
    #[error("a claimed key does not own its coin")]
    NotOwned,
    #[error("the amounts are invalid")]
    Amounts,
    #[error("the expiry height is out of range")]
    ExpiryOutOfRange,
    #[error("the transaction expires before NU8 can be active")]
    ExpiresBeforeActivation,
    #[error("the request differs from the approved review")]
    ReviewChanged,
    #[error("signing failed")]
    Signing,
}

/// The signing account, derived by the caller from the same seed it passes.
#[derive(Clone, Copy, Debug)]
pub struct PqAccount {
    pub network: NetworkId,
    pub commitment: AccountCommitment,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum PqOutputKind {
    Transparent = 1,
    PqTransparent = 2,
}

/// One output, described only by what the transaction itself commits to.
pub struct PqReviewOutput {
    kind: PqOutputKind,
    address: String,
    value: u64,
    change: bool,
}

impl PqReviewOutput {
    pub const fn kind(&self) -> PqOutputKind {
        self.kind
    }

    /// A transparent address, or the unified address of the single PQ receiver.
    pub fn address(&self) -> &str {
        &self.address
    }

    pub const fn value(&self) -> u64 {
        self.value
    }

    /// Whether this seed derives the key that owns the output.
    pub const fn is_change(&self) -> bool {
        self.change
    }
}

impl Drop for PqReviewOutput {
    fn drop(&mut self) {
        self.address.zeroize();
    }
}

/// Everything the user approves. Amounts are in zatoshis.
pub struct PqReview {
    input_value: u64,
    outputs: Vec<PqReviewOutput>,
    fee: u64,
    expiry_height: u32,
    hash: ReviewHash,
}

// Addresses and amounts stay out of diagnostic output.
impl std::fmt::Debug for PqReview {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("PqReview").finish_non_exhaustive()
    }
}

impl PqReview {
    pub const fn input_value(&self) -> u64 {
        self.input_value
    }

    /// Every output in transaction order, change included.
    pub fn outputs(&self) -> &[PqReviewOutput] {
        &self.outputs
    }

    /// The spent value less every output.
    pub const fn fee(&self) -> u64 {
        self.fee
    }

    pub const fn expiry_height(&self) -> u32 {
        self.expiry_height
    }

    /// Commits to the whole request and to every fact above.
    pub const fn hash(&self) -> ReviewHash {
        self.hash
    }
}

/// Checks a request and describes it for approval. Makes no signature.
pub fn review(
    seed: &[u8],
    account: PqAccount,
    request: &PqTransparentRequest,
) -> Result<PqReview, PqError> {
    admit(account, request)?;
    let seed = SecretVec::new(seed.to_vec());
    Ok(check(&seed, request)?.review)
}

/// Repeats every check, requires the result to be the approved review, then
/// signs. The signature is verified before it is returned.
pub fn sign(
    seed: &[u8],
    account: PqAccount,
    request: &PqTransparentRequest,
    approved: ReviewHash,
) -> Result<PqTransparentResponse, PqError> {
    admit(account, request)?;
    let seed = SecretVec::new(seed.to_vec());
    let checked = check(&seed, request)?;
    if checked.review.hash != approved {
        return Err(PqError::ReviewChanged);
    }
    let signed = signer(&seed)?
        .sign(&[PqSignRequest {
            origin: checked.key,
            message: checked.message.digest.to_vec(),
            ctx: checked.message.context.to_vec(),
        }])
        .map_err(|_| PqError::Signing)?;
    let signature = Zeroizing::new(
        signed
            .into_iter()
            .next()
            .map(|signature| signature.0)
            .ok_or(PqError::Signing)?,
    );
    transparent::pq::verify(
        ParameterSet::Bonsai,
        &checked.message.public_key,
        &checked.message.digest,
        checked.message.context,
        &signature,
    )
    .map_err(|_| PqError::Signing)?;
    let signature = PqInputSignature::new(0, &signature).map_err(|_| PqError::Signing)?;
    PqTransparentResponse::new(request, vec![signature]).map_err(|_| PqError::Signing)
}

/// Runs before the seed is copied or any transaction byte is read.
fn admit(account: PqAccount, request: &PqTransparentRequest) -> Result<(), PqError> {
    if account.network != NetworkId::Testnet || request.network() != NetworkId::Testnet {
        return Err(PqError::WrongNetwork);
    }
    if request.account_commitment() != account.commitment {
        return Err(PqError::WrongAccount);
    }
    Ok(())
}

/// Testnet with NU8 treated as active. NU8 is unscheduled upstream and cannot
/// precede NU7, so the NU7 height is the earliest it could be.
#[derive(Clone, Copy)]
struct Nu8Testnet;

impl Nu8Testnet {
    /// The offline signer has no chain tip, so it proposes the earliest height.
    fn target(self) -> Result<BlockHeight, PqError> {
        self.activation_height(NetworkUpgrade::Nu8)
            .ok_or(PqError::Unsupported)
    }
}

impl Parameters for Nu8Testnet {
    fn network_type(&self) -> NetworkType {
        NetworkType::Test
    }

    fn activation_height(&self, upgrade: NetworkUpgrade) -> Option<BlockHeight> {
        TestNetwork.activation_height(match upgrade {
            NetworkUpgrade::Nu8 => NetworkUpgrade::Nu7,
            other => other,
        })
    }
}

fn signer(seed: &SecretVec<u8>) -> Result<SeedPqSigner<'_>, PqError> {
    SeedPqSigner::new(seed, &Nu8Testnet, Nu8Testnet.target()?).map_err(|_| PqError::Signing)
}

/// What upstream computed from the transaction's effects for the one PQ input.
struct SigningMessage {
    public_key: Vec<u8>,
    digest: [u8; 32],
    context: &'static [u8],
}

struct Checked {
    review: PqReview,
    key: PqKeyOrigin,
    message: SigningMessage,
}

fn check(seed: &SecretVec<u8>, request: &PqTransparentRequest) -> Result<Checked, PqError> {
    let preflight = preflight::pczt(request.pczt())?;
    let target = Nu8Testnet.target()?;
    if preflight.expiry_height == 0 || preflight.expiry_height > MAX_EXPIRY_HEIGHT {
        return Err(PqError::ExpiryOutOfRange);
    }
    if preflight.expiry_height < u64::from(u32::from(target)) {
        return Err(PqError::ExpiresBeforeActivation);
    }
    let mut pczt = Pczt::parse(request.pczt(), &Nu8Testnet, target).map_err(map_parse)?;
    // One transaction has one encoding, so the parsed fields are all the bytes.
    if *Zeroizing::new(pczt.serialize()) != request.pczt() {
        return Err(PqError::Malformed);
    }
    let funding = funding(request)?;

    let [input] = pczt.pq_transparent().inputs() else {
        return Err(PqError::InputCount);
    };
    if input.prevout_txid().is_null() {
        return Err(PqError::Outpoint);
    }
    if funding.txid() != *input.prevout_txid() {
        return Err(PqError::Funding);
    }
    let funding = [funding];
    pczt.verify_spent_coins(&funding)
        .map_err(|_| PqError::Funding)?;

    let mut keys = OwnKeys::new(seed)?;
    let (key, public_key) = keys.derive(input.key_origin().ok_or(PqError::KeyOrigin)?)?;
    if commitment(&public_key)? != *input.coin().commitment() {
        return Err(PqError::NotOwned);
    }
    let input_value = input.coin().value().into_u64();
    let outputs = outputs(&pczt, &mut keys, key.index)?;
    let fee = outputs
        .iter()
        .try_fold(input_value, |left, output| left.checked_sub(output.value))
        .ok_or(PqError::Amounts)?;
    if pczt.fee().map_err(|_| PqError::Amounts)?.into_u64() != fee {
        return Err(PqError::Amounts);
    }
    let expiry_height = u32::from(pczt.expiry_height());

    let message = signing_message(&mut pczt, &funding)?;
    if message.public_key != public_key {
        return Err(PqError::NotOwned);
    }
    let mut review = PqReview {
        input_value,
        outputs,
        fee,
        expiry_height,
        hash: ReviewHash::new([0; 32]),
    };
    review.hash = review_hash(request, &review, &message)?;
    Ok(Checked {
        review,
        key,
        message,
    })
}

fn map_parse(error: pczt::v3::Error) -> PqError {
    use pczt::v3::Error;
    match error {
        Error::WrongNetwork => PqError::WrongNetwork,
        Error::InvalidExpiryHeight => PqError::ExpiryOutOfRange,
        Error::Inactive => PqError::ExpiresBeforeActivation,
        Error::DuplicateInput => PqError::Outpoint,
        Error::InvalidAmounts => PqError::Amounts,
        Error::InvalidVersion
        | Error::UnsupportedLockTime
        | Error::UnsupportedBundle
        | Error::InvalidLegacy
        | Error::InvalidIronwood
        | Error::InvalidIndex => PqError::Unsupported,
        Error::InvalidEncoding
        | Error::InvalidPq(_)
        | Error::EffectsMismatch
        | Error::InvalidSignature
        | Error::Unfinalized => PqError::Malformed,
    }
}

/// Parses the one funding transaction. Its size is already bounded, and the
/// upstream reader grows each collection only as it reads bytes for it.
fn funding(request: &PqTransparentRequest) -> Result<Transaction, PqError> {
    let mut transactions = request.funding();
    let (Some(bytes), None) = (transactions.next(), transactions.next()) else {
        return Err(PqError::InputCount);
    };
    // Only a v7 transaction can create a post-quantum coin.
    let overwintered = (1 << 31) | V7_TX_VERSION;
    let header = [
        overwintered.to_le_bytes(),
        V7_VERSION_GROUP_ID.to_le_bytes(),
    ]
    .concat();
    if !bytes.starts_with(&header) {
        return Err(PqError::Funding);
    }
    let mut rest = bytes;
    let transaction =
        Transaction::read(&mut rest, BranchId::Nu8).map_err(|_| PqError::Malformed)?;
    if !rest.is_empty() {
        return Err(PqError::Malformed);
    }
    Ok(transaction)
}

fn commitment(public_key: &[u8; PQ_PUBLIC_KEY_BYTES]) -> Result<[u8; 32], PqError> {
    single_key::commitment(ParameterSet::Bonsai, public_key).map_err(|_| PqError::Signing)
}

/// Re-derives the keys that key origins name. An origin is a claim by the host;
/// only a key derived here proves ownership.
struct OwnKeys<'a> {
    seed: &'a SecretVec<u8>,
    fingerprint: [u8; 32],
    derived: Vec<(PqKeyIndex, [u8; PQ_PUBLIC_KEY_BYTES])>,
}

impl<'a> OwnKeys<'a> {
    fn new(seed: &'a SecretVec<u8>) -> Result<Self, PqError> {
        let fingerprint = SeedFingerprint::from_seed(seed.expose_secret())
            .ok_or(PqError::Signing)?
            .to_bytes();
        Ok(Self {
            seed,
            fingerprint,
            derived: Vec::new(),
        })
    }

    fn derive(
        &mut self,
        origin: &KeyOrigin,
    ) -> Result<(PqKeyOrigin, [u8; PQ_PUBLIC_KEY_BYTES]), PqError> {
        let policy = PqKeyPolicy::first_slice();
        if *origin.seed_fingerprint() != self.fingerprint
            || origin.account() != u32::from(AccountId::ZERO)
            || origin.profile() != policy.profile.code()
            || origin.derivation_version() != DERIVATION_VERSION
        {
            return Err(PqError::KeyOrigin);
        }
        // A key range excludes its end, so the last index cannot be derived.
        let index = PqKeyIndex::new(origin.key_index())
            .filter(|index| *index != PqKeyIndex::MAX)
            .ok_or(PqError::KeyOrigin)?;
        let key = PqKeyOrigin {
            network: NetworkType::Test,
            account: AccountId::ZERO,
            policy,
            index,
        };
        if let Some((_, public_key)) = self.derived.iter().find(|(known, _)| *known == index) {
            return Ok((key, *public_key));
        }
        let public_key = signer(self.seed)?
            .keygen_public(key.account, policy, index..index.saturating_add(1))
            .map_err(|_| PqError::Signing)?
            .first()
            .ok_or(PqError::Signing)?
            .public_key;
        self.derived.push((index, public_key));
        Ok((key, public_key))
    }
}

fn outputs(
    pczt: &Pczt,
    keys: &mut OwnKeys<'_>,
    spent: PqKeyIndex,
) -> Result<Vec<PqReviewOutput>, PqError> {
    let mut reviewed = Vec::new();
    for output in pczt.transparent().outputs() {
        let address = match TransparentAddress::from_script_pubkey(output.script_pubkey())
            .ok_or(PqError::Unsupported)?
        {
            TransparentAddress::PublicKeyHash(hash) => {
                ZcashAddress::from_transparent_p2pkh(NetworkType::Test, hash)
            }
            TransparentAddress::ScriptHash(hash) => {
                ZcashAddress::from_transparent_p2sh(NetworkType::Test, hash)
            }
        }
        .encode();
        if output
            .user_address()
            .as_ref()
            .is_some_and(|claimed| *claimed != address)
        {
            return Err(PqError::Unsupported);
        }
        reviewed.push(PqReviewOutput {
            kind: PqOutputKind::Transparent,
            address,
            value: output.value().into_u64(),
            change: false,
        });
    }
    for output in pczt.pq_transparent().outputs() {
        let paid = output.txout();
        let ParameterSet::Bonsai = paid.parameters();
        if let Some(origin) = output.key_origin() {
            let (key, public_key) = keys.derive(origin)?;
            if commitment(&public_key)? != *paid.commitment() {
                return Err(PqError::NotOwned);
            }
            // A restored wallet looks only this far past a funded key, so change
            // sent further would be hidden here and lost on restore.
            if key.index > spent.saturating_add(PQ_KEY_WINDOW) {
                return Err(PqError::KeyOrigin);
            }
        }
        reviewed.push(PqReviewOutput {
            kind: PqOutputKind::PqTransparent,
            address: pq_lookup::encode(
                NetworkType::Test,
                PqReceiver::new(PqScheme::Bonsai, *paid.commitment()),
            ),
            value: paid.value().into_u64(),
            change: output.key_origin().is_some(),
        });
    }
    if reviewed.iter().any(|output| output.value == 0) {
        return Err(PqError::Amounts);
    }
    Ok(reviewed)
}

/// Upstream computes the digest from the transaction's effects. Declining to
/// sign inside the callback keeps the signature out of the PCZT.
fn signing_message(pczt: &mut Pczt, funding: &[Transaction]) -> Result<SigningMessage, PqError> {
    let mut messages = Vec::new();
    pczt.sign_bonsai(funding, |request| {
        messages.push(SigningMessage {
            public_key: request.public_key().to_vec(),
            digest: *request.digest(),
            context: request.signing_context(),
        });
        Ok::<_, Infallible>(None)
    })
    .map_err(|_| PqError::Malformed)?;
    let mut messages = messages.into_iter();
    match (messages.next(), messages.next()) {
        (Some(message), None) => Ok(message),
        _ => Err(PqError::InputCount),
    }
}

fn review_hash(
    request: &PqTransparentRequest,
    review: &PqReview,
    message: &SigningMessage,
) -> Result<ReviewHash, PqError> {
    let length = |value: usize| u32::try_from(value).map_err(|_| PqError::ResourceLimit);
    let mut hash = Sha256::new();
    hash.update(REVIEW_DOMAIN);
    hash.update(request.request_digest().as_bytes());
    hash.update(message.digest);
    hash.update(review.input_value.to_be_bytes());
    hash.update(review.fee.to_be_bytes());
    hash.update(review.expiry_height.to_be_bytes());
    hash.update(length(review.outputs.len())?.to_be_bytes());
    for output in &review.outputs {
        hash.update([output.kind as u8, u8::from(output.change)]);
        hash.update(output.value.to_be_bytes());
        hash.update(length(output.address.len())?.to_be_bytes());
        hash.update(output.address.as_bytes());
    }
    Ok(ReviewHash::new(hash.finalize().into()))
}
