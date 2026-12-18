//! Review and signing of one experimental post-quantum transparent transaction, and
//! export of the public keys and the address a wallet receives at.
//!
//! A transaction spends a few post-quantum coins, or spends ordinary transparent coins
//! of the account to its own post-quantum key or to another wallet's post-quantum
//! address. Spent post-quantum coins can also move to the account's own transparent or
//! shielded balance, or pay another wallet's Ironwood receiver.
//!
//! Review and signing use the selected account's network and require the request,
//! transaction and account key origins to agree with it.
//!
//! Review and signing run the same checks over the same request bytes. A review
//! commits to the whole request; signing recomputes it and refuses any difference.
//!
//! Review has no seed, so it cannot prove that a post-quantum key belongs to this
//! account. It reports such claims as claims. Signing proves every one of them
//! before it signs, so no signature exists for a review that showed a false claim.

mod keys;
mod linked_tex;
mod move_in;
pub(crate) mod round;
pub use round::sign_coin_member;
mod preflight;
mod shielding;
mod transparent_key;

#[cfg(test)]
mod signature_tests;

pub use keys::{account_keys, receive_address};
pub(crate) use preflight::round_payment;

use crate::consensus_parameters::network_parameters;
use crate::signing_round_verification::SigningRoundVerifiedIntermediate;
use pczt::v3::Pczt;
use secrecy::{ExposeSecret as _, SecretVec};
use sha2::{Digest as _, Sha256};
use transparent::{
    address::{Script, TransparentAddress},
    pq::{ParameterSet, single_key},
};
use vault_protocol::{
    AccountCommitment, NetworkId, ReviewHash,
    pq_transparent::{PqInputSignature, PqTransparentRequest, PqTransparentResponse},
};
use zakura_pq_keys::{
    PqKeyIndex, PqKeyOrigin, PqKeyPolicy, PqKeyScope, PqSignRequest, PqSigner as _, SeedPqSigner,
};
use zcash_address::{
    ToAddress as _, ZcashAddress,
    unified::{PqReceiver, PqScheme, pq_lookup},
};
use zcash_primitives::transaction::{
    Transaction,
    fees::{FeeRule as _, transparent::InputSize, zip317::FeeRule},
    pq::{
        pczt::{KeyOrigin, Output as PqOutput, ParseError},
        pq_input_size, single_key_script_sig_len,
    },
    v7::PqTxOut,
};
use zcash_protocol::{
    consensus::{BlockHeight, BranchId, Network, NetworkConstants, NetworkUpgrade, Parameters},
    constants::{V7_TX_VERSION, V7_VERSION_GROUP_ID},
};
use zeroize::{Zeroize as _, Zeroizing};
#[cfg(test)]
use zip32::AccountId;

/// The ZIP that defines the single-key tree this account's keys derive in.
const ZIP_333: u32 = 333;

/// Why a request was refused. Carries no request data.
#[derive(Clone, Copy, Debug, PartialEq, Eq, thiserror::Error)]
pub enum PqError {
    #[error("the request or transaction is for another network")]
    WrongNetwork,
    #[error("the request is for another account")]
    WrongAccount,
    #[error("the request is malformed")]
    Malformed,
    #[error("the request exceeds a resource limit")]
    ResourceLimit,
    #[error("the request contains something this signer does not review")]
    Unsupported,
    #[error("a request must spend one to sixteen post-quantum coins or only ordinary coins")]
    InputCount,
    #[error("this payment supports only one external recipient")]
    MultipleExternalRecipients,
    #[error("the spent outpoint is null or duplicated")]
    Outpoint,
    #[error("the funding transactions are not those that created the spent coins")]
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

/// The signing account. Review takes it from viewing data; signing from the seed.
#[derive(Clone, Copy)]
pub struct PqAccount {
    pub account_index: vault_protocol::VaultAccountIndex,
    pub network: NetworkId,
    pub commitment: AccountCommitment,
    pub seed_fingerprint: [u8; 32],
    /// The BIP 44 account public key: its chain code, then its compressed key.
    pub transparent_account: [u8; 65],
    /// The raw Orchard full viewing key, which also views Ironwood.
    pub orchard_viewing_key: [u8; 96],
}

impl PqAccount {
    fn params(&self) -> Network {
        network_parameters(self.network)
    }
}

/// What a request spends.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PqSpend {
    /// Post-quantum coins.
    PqCoins { inputs: usize },
    /// Ordinary coins of the account, paying its own external PQ key, another
    /// wallet's PQ address, or both.
    MoveIn { inputs: usize },
    /// Post-quantum coins of A, then the one ordinary input of the linked TEX
    /// payment B that spends A's intermediate output.
    LinkedTex { inputs: usize },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum PqOutputKind {
    Transparent = 1,
    PqTransparent = 2,
    /// Returns to a transparent address that review proves ours.
    TransparentChange = 3,
    /// Becomes a shielded note that review proves ours.
    Shielded = 4,
    /// The intermediate output of A, owned by the account and spent by B.
    Ephemeral = 5,
    /// An authenticated Ironwood payment outside the selected account.
    ShieldedPayment = 6,
}

/// What the user approves. A transparent-funded request moves in unless it pays
/// another wallet, when it sends; a payment to an own external PQ key still sends
/// value in the conservative review total.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum PqAction {
    // Stable tags in the version 2 review hash, independent of declaration order.
    Send = 0,
    MoveIn = 1,
    MoveOut = 2,
    Shielding = 3,
    /// A Bonsai payment through an owned intermediate to a TEX address.
    TexPayment = 4,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum PqOutputRole {
    // Stable tags in the version 2 review hash, independent of declaration order.
    Recipient = 0,
    /// An external own-key payment. Only signing proves the ownership claim;
    /// scope 0 is never internal change and its value counts as leaving.
    OwnAddressPayment = 1,
    /// Review proved ownership using the viewing identity.
    VerifiedReturn = 2,
    /// Review proved that B spends this output of A in full.
    Intermediate = 3,
}

/// One output, described only by what the transaction itself commits to.
pub struct PqReviewOutput {
    kind: PqOutputKind,
    address: String,
    value: u64,
    claimed_own_key: bool,
    unusual_index: bool,
}

impl PqReviewOutput {
    pub const fn kind(&self) -> PqOutputKind {
        self.kind
    }

    /// A transparent address, or the unified address of the single PQ or Orchard receiver.
    pub fn address(&self) -> &str {
        &self.address
    }

    pub const fn value(&self) -> u64 {
        self.value
    }

    /// Whether the host claims that this account owns the PQ output. A review cannot
    /// prove it; signing refuses the request if it is false.
    pub const fn is_claimed_own_key(&self) -> bool {
        self.claimed_own_key
    }

    pub const fn role(&self) -> PqOutputRole {
        if self.claimed_own_key {
            PqOutputRole::OwnAddressPayment
        } else {
            match self.kind {
                PqOutputKind::Ephemeral => PqOutputRole::Intermediate,
                PqOutputKind::TransparentChange | PqOutputKind::Shielded => {
                    PqOutputRole::VerifiedReturn
                }
                PqOutputKind::Transparent
                | PqOutputKind::PqTransparent
                | PqOutputKind::ShieldedPayment => PqOutputRole::Recipient,
            }
        }
    }

    pub const fn stays_in_account(&self) -> bool {
        matches!(self.role(), PqOutputRole::VerifiedReturn)
    }

    /// Whether the headline counts this output and shows it first.
    pub fn in_headline(&self, action: PqAction) -> bool {
        match action {
            PqAction::TexPayment => self.role() == PqOutputRole::Recipient,
            PqAction::Send => matches!(
                self.role(),
                PqOutputRole::Recipient | PqOutputRole::OwnAddressPayment
            ),
            PqAction::MoveIn => self.role() == PqOutputRole::OwnAddressPayment,
            PqAction::MoveOut | PqAction::Shielding => self.role() == PqOutputRole::VerifiedReturn,
        }
    }
}

impl Drop for PqReviewOutput {
    fn drop(&mut self) {
        self.address.zeroize();
    }
}

/// The two fees of a linked TEX payment, from the verified transactions. B spends
/// all of A's intermediate output: B's payment plus its fee equals that output.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct PqLinkedTexFees {
    intermediate: u64,
    transfer_fee: u64,
    payment_fee: u64,
}

impl PqLinkedTexFees {
    /// A's intermediate output, which B spends in full.
    pub const fn intermediate(&self) -> u64 {
        self.intermediate
    }

    /// A's fee, for the Bonsai transfer to the intermediate.
    pub const fn transfer_fee(&self) -> u64 {
        self.transfer_fee
    }

    /// B's fee, for the payment to the TEX address.
    pub const fn payment_fee(&self) -> u64 {
        self.payment_fee
    }
}

/// Everything the user approves. Amounts are in zatoshis.
pub struct PqReview {
    spend: PqSpend,
    input_value: u64,
    outputs: Vec<PqReviewOutput>,
    fee: u64,
    fee_above_standard: bool,
    intermediate: Option<SigningRoundVerifiedIntermediate>,
    linked_tex: Option<PqLinkedTexFees>,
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
    pub const fn intermediate(&self) -> Option<SigningRoundVerifiedIntermediate> {
        self.intermediate
    }

    /// Both fees of a linked TEX payment; `None` for every other action. Its
    /// outputs are A's intermediate first, then A's own-key payments, then B's
    /// TEX payment last.
    pub const fn linked_tex(&self) -> Option<PqLinkedTexFees> {
        self.linked_tex
    }

    pub const fn spend(&self) -> PqSpend {
        self.spend
    }

    pub const fn input_value(&self) -> u64 {
        self.input_value
    }

    /// Every output in transaction order, change included.
    pub fn outputs(&self) -> &[PqReviewOutput] {
        &self.outputs
    }

    pub fn recipient_count(&self) -> usize {
        self.outputs
            .iter()
            .filter(|output| {
                matches!(
                    output.role(),
                    PqOutputRole::Recipient | PqOutputRole::OwnAddressPayment
                )
            })
            .count()
    }

    pub fn action(&self) -> PqAction {
        let pays_another_wallet = self
            .outputs
            .iter()
            .any(|output| output.role() == PqOutputRole::Recipient);
        if matches!(self.spend, PqSpend::LinkedTex { .. }) {
            PqAction::TexPayment
        } else if matches!(self.spend, PqSpend::MoveIn { .. }) && !pays_another_wallet {
            // A move-in that also pays another wallet is a payment, and its
            // headline counts that recipient too.
            PqAction::MoveIn
        } else if self.recipient_count() != 0 {
            PqAction::Send
        } else if self
            .outputs
            .iter()
            .any(|output| output.kind == PqOutputKind::TransparentChange)
        {
            PqAction::MoveOut
        } else if self
            .outputs
            .iter()
            .any(|output| output.kind == PqOutputKind::Shielded)
        {
            PqAction::Shielding
        } else {
            PqAction::MoveIn
        }
    }

    // Review subtracts each output from the input with checked_sub before
    // constructing PqReview. Every subset sum is bounded by input_value.
    pub fn headline_value(&self) -> u64 {
        let action = self.action();
        self.outputs
            .iter()
            .filter(|output| output.in_headline(action))
            .map(PqReviewOutput::value)
            .sum()
    }

    pub fn kept_value(&self) -> u64 {
        self.outputs
            .iter()
            .filter(|output| output.stays_in_account())
            .map(PqReviewOutput::value)
            .sum()
    }

    /// Fees and payments, including own scope-0 PQ payments, count as leaving.
    pub fn total_leaving(&self) -> u64 {
        self.input_value - self.kept_value()
    }

    /// The spent value less every output.
    pub const fn fee(&self) -> u64 {
        self.fee
    }

    /// Display-only; never refuses a request.
    pub fn fee_above_standard(&self) -> bool {
        self.fee_above_standard
    }

    /// Display-only: an own transparent address is so far along that a restored wallet
    /// may not look there.
    pub fn change_index_unusual(&self) -> bool {
        self.outputs.iter().any(|output| output.unusual_index)
    }

    pub const fn expiry_height(&self) -> u32 {
        self.expiry_height
    }

    /// Commits to the whole request and to every fact above.
    pub const fn hash(&self) -> ReviewHash {
        self.hash
    }
}

/// Checks a request without the seed and describes it for approval.
pub fn review(account: PqAccount, request: &PqTransparentRequest) -> Result<PqReview, PqError> {
    Ok(check(&account, request)?.review)
}

/// Repeats every check, requires the result to be the approved review, proves
/// every ownership claim in it, then signs. Every signature is verified before any
/// is returned.
pub fn sign(
    seed: &[u8],
    account: PqAccount,
    request: &PqTransparentRequest,
    approved: ReviewHash,
) -> Result<PqTransparentResponse, PqError> {
    let checked = check(&account, request)?;
    if checked.review.hash != approved {
        return Err(PqError::ReviewChanged);
    }
    let seed = SecretVec::new(seed.to_vec());
    prove_ownership(&seed, &account, &checked.claims)?;
    match checked.signing {
        Signing::PqCoins(coins) => {
            let signatures = sign_pq_coins(&seed, account.params(), &coins)?;
            PqTransparentResponse::new(request, signatures).map_err(|_| PqError::Signing)
        }
        // Both transactions are signed and every signature verified, or nothing is returned.
        Signing::LinkedTex(coins, child) => {
            let parent = sign_pq_coins(&seed, account.params(), &coins)?;
            let child = move_in::sign(seed.expose_secret(), &account, &[*child])?;
            PqTransparentResponse::for_linked_tex(request, parent, child)
                .map_err(|_| PqError::Signing)
        }
        Signing::MoveIn(inputs) => {
            let signatures = move_in::sign(seed.expose_secret(), &account, &inputs)?;
            PqTransparentResponse::for_transparent_inputs(request, signatures)
                .map_err(|_| PqError::Signing)
        }
    }
}

fn sign_pq_coins(
    seed: &SecretVec<u8>,
    params: Network,
    coins: &[PqCoin],
) -> Result<Vec<PqInputSignature>, PqError> {
    let requests: Vec<_> = coins
        .iter()
        .map(|PqCoin { key, message }| PqSignRequest {
            origin: *key,
            message: message.digest.to_vec(),
            ctx: message.context.to_vec(),
        })
        .collect();
    let signed: Vec<_> = signer(seed, params)?
        .sign(&requests)
        .map_err(|_| PqError::Signing)?
        .into_iter()
        .map(|signature| Zeroizing::new(signature.0))
        .collect();
    if signed.len() != coins.len() {
        return Err(PqError::Signing);
    }
    let mut signatures = Vec::with_capacity(coins.len());
    for (index, (PqCoin { message, .. }, signature)) in (0..).zip(coins.iter().zip(&signed)) {
        verify_signature_result(message, signature)?;
        signatures.push(PqInputSignature::new(index, signature).map_err(|_| PqError::Signing)?);
    }
    Ok(signatures)
}

fn verify_signature_result(message: &SigningMessage, signature: &[u8]) -> Result<(), PqError> {
    // This includes verification and additionally requires the smallest qualifying counters.
    if transparent::pq::bonsai::is_canonical(
        &message.public_key,
        &message.digest,
        message.context,
        signature,
    ) {
        Ok(())
    } else {
        Err(PqError::Signing)
    }
}

/// Runs before any transaction byte is read.
fn admit(
    account: &PqAccount,
    network: NetworkId,
    commitment: AccountCommitment,
) -> Result<(), PqError> {
    if account.network != network {
        return Err(PqError::WrongNetwork);
    }
    if commitment != account.commitment {
        return Err(PqError::WrongAccount);
    }
    Ok(())
}

/// The offline signer has no chain tip. Use the first height of the signing era
/// on the selected network.
fn nu8_target(params: Network) -> Result<BlockHeight, PqError> {
    params
        .activation_height(NetworkUpgrade::Nu8)
        .ok_or(PqError::Unsupported)
}

fn signer(seed: &SecretVec<u8>, params: Network) -> Result<SeedPqSigner<'_>, PqError> {
    SeedPqSigner::new(seed, &params, nu8_target(params)?).map_err(|_| PqError::Signing)
}

/// What upstream computed from the transaction's effects for one PQ input.
struct SigningMessage {
    public_key: Vec<u8>,
    digest: [u8; 32],
    context: &'static [u8],
}

/// One PQ input: the key that the host says owns it, and what that key signs.
struct PqCoin {
    key: PqKeyOrigin,
    message: SigningMessage,
}

/// What the host says about a coin: that this account's key owns it.
struct Claim {
    key: PqKeyOrigin,
    commitment: [u8; 32],
}

/// What signing needs from the kind of spend that was checked.
enum Signing {
    PqCoins(Vec<PqCoin>),
    MoveIn(Vec<move_in::Input>),
    /// A's post-quantum coins and B's one ordinary input.
    LinkedTex(Vec<PqCoin>, Box<move_in::Input>),
}

/// Count outputs, even when two pay the same address. Own-key claims
/// count as leaving but signing must prove them before any signature.
fn require_single_external(outputs: &[PqReviewOutput]) -> Result<(), PqError> {
    if outputs
        .iter()
        .filter(|output| output.role() == PqOutputRole::Recipient)
        .count()
        > 1
    {
        return Err(PqError::MultipleExternalRecipients);
    }
    Ok(())
}

/// One kind of spend, checked except for its fee.
struct Spent {
    input_value: u64,
    outputs: Vec<PqReviewOutput>,
    claims: Vec<Claim>,
    signing: Signing,
}

struct Checked {
    review: PqReview,
    /// Every claim the review shows or relies on.
    claims: Vec<Claim>,
    signing: Signing,
}

fn check(account: &PqAccount, request: &PqTransparentRequest) -> Result<Checked, PqError> {
    admit(account, request.network(), request.account_commitment())?;
    let params = account.params();
    let preflight = preflight::pczt(request.pczt(), params.network_type().coin_type())?;
    let target = nu8_target(params)?;
    // Upstream allows expiry 0, a transaction that never expires; a request must expire.
    // The parser refuses an expiry above the node's maximum or before NU8's activation
    // (`map_parse`), so neither bound is repeated here.
    if preflight.expiry_height == 0 {
        return Err(PqError::ExpiryOutOfRange);
    }
    let mut pczt = Pczt::parse(request.pczt(), &params, target).map_err(map_parse)?;
    // One transaction has one encoding, so the parsed fields are all the bytes.
    if *Zeroizing::new(pczt.serialize()) != request.pczt() {
        return Err(PqError::Malformed);
    }
    // Preflight admits post-quantum inputs or ordinary inputs, never both.
    let Spent {
        input_value,
        outputs,
        claims,
        mut signing,
    } = if pczt.transparent().inputs().is_empty() {
        check_pq_coins(account, request, &mut pczt, preflight.ironwood.as_ref())?
    } else {
        move_in::check(account, request, &pczt)?
    };
    let fee = outputs
        .iter()
        .try_fold(input_value, |left, output| left.checked_sub(output.value))
        .ok_or(PqError::Amounts)?;
    if pczt.fee().map_err(|_| PqError::Amounts)?.into_u64() != fee {
        return Err(PqError::Amounts);
    }
    let mut review = PqReview {
        spend: match &signing {
            Signing::PqCoins(coins) => PqSpend::PqCoins {
                inputs: coins.len(),
            },
            Signing::MoveIn(inputs) => PqSpend::MoveIn {
                inputs: inputs.len(),
            },
            Signing::LinkedTex(..) => return Err(PqError::Unsupported),
        },
        input_value,
        outputs,
        fee,
        intermediate: None,
        linked_tex: None,
        fee_above_standard: fee
            > conventional_fee(
                &pczt,
                params,
                target,
                preflight.ironwood.as_ref().map_or(0, |notes| notes.len()),
            )?,
        expiry_height: u32::from(pczt.expiry_height()),
        hash: ReviewHash::new([0; 32]),
    };
    if let Some(child) = request.tex_child() {
        // Only a Bonsai payment funds a linked TEX payment.
        let Signing::PqCoins(coins) = signing else {
            return Err(PqError::Unsupported);
        };
        let input = linked_tex::check(account, &pczt, child, &mut review)?;
        review.spend = PqSpend::LinkedTex {
            inputs: coins.len(),
        };
        signing = Signing::LinkedTex(coins, Box::new(input));
    }
    review.hash = review_hash(request, &review, &signing)?;
    Ok(Checked {
        review,
        claims,
        signing,
    })
}

/// The pinned NU8 fee rule for an ordinary round payment's verified shapes.
pub(crate) fn conventional_round_fee(
    pczt: &Pczt,
    params: &Network,
    target: BlockHeight,
    ironwood_actions: usize,
) -> Result<u64, PqError> {
    conventional_fee(pczt, *params, target, ironwood_actions)
}

/// Applies the pinned NU8 fee rule to the same verified input and output shapes.
fn conventional_fee(
    pczt: &Pczt,
    params: Network,
    target: BlockHeight,
    ironwood_actions: usize,
) -> Result<u64, PqError> {
    let pq_sizes = pczt
        .pq_transparent()
        .inputs()
        .iter()
        .map(|input| {
            let body = input.body().ok_or(PqError::Unsupported)?;
            Ok(pq_input_size(single_key_script_sig_len(
                input.coin().parameters(),
                body.len(),
            )))
        })
        .collect::<Result<Vec<_>, PqError>>()?;
    // The policy above proved every legacy input P2PKH. Use upstream's standard
    // estimate and its v7 sighash record, exactly as the transaction builder does.
    let legacy_sizes = pczt
        .transparent()
        .inputs()
        .iter()
        .map(|_| InputSize::STANDARD_P2PKH.for_legacy_spend_at(&params, target));
    let outputs = pczt
        .transparent()
        .outputs()
        .iter()
        .map(|output| 8 + Script::from(output.script_pubkey()).serialized_size())
        .chain(std::iter::repeat_n(
            PqTxOut::SERIALIZED_SIZE,
            pczt.pq_transparent().outputs().len(),
        ));
    FeeRule::standard()
        .fee_required_with_pq(
            &params,
            target,
            legacy_sizes,
            pq_sizes,
            outputs,
            0,
            0,
            0,
            ironwood_actions,
        )
        .map(|fee| fee.into_u64())
        .map_err(|_| PqError::Amounts)
}

/// Checks each post-quantum coin against the transaction that created it.
fn check_pq_coins(
    account: &PqAccount,
    request: &PqTransparentRequest,
    pczt: &mut Pczt,
    ironwood: Option<&[shielding::SealedNote<'_>; shielding::ACTIONS]>,
) -> Result<Spent, PqError> {
    let funding = request
        .funding()
        .map(funding)
        .collect::<Result<Vec<_>, _>>()?;
    let mut sources = Vec::new();
    for input in pczt.pq_transparent().inputs() {
        let source = *input.prevout_txid();
        if source.is_null() {
            return Err(PqError::Outpoint);
        }
        if !sources.contains(&source) {
            sources.push(source);
        }
    }
    // Exactly the transactions the coins come from, each once.
    if !funding.iter().map(Transaction::txid).eq(sources) {
        return Err(PqError::Funding);
    }
    pczt.verify_spent_coins(&funding)
        .map_err(|_| PqError::Funding)?;

    checked_coins(account, pczt, ironwood)
}

fn checked_coins(
    account: &PqAccount,
    pczt: &mut Pczt,
    ironwood: Option<&[shielding::SealedNote<'_>; shielding::ACTIONS]>,
) -> Result<Spent, PqError> {
    let mut claims = Vec::new();
    let mut input_value = 0u64;
    for input in pczt.pq_transparent().inputs() {
        let source = *input.prevout_txid();
        if source.is_null() {
            return Err(PqError::Outpoint);
        }

        let coin = input.coin();
        // The one key that signs. Another seed's key cannot be signed for here.
        let mut origins = input.key_origins().values();
        let origin = match (origins.next(), origins.next()) {
            (Some(origin), None) => origin,
            _ => return Err(PqError::KeyOrigin),
        };
        claims.push(claim(account, origin, *coin.commitment())?);
        input_value = input_value
            .checked_add(coin.value().into_u64())
            .ok_or(PqError::Amounts)?;
    }
    let highest = claims.iter().map(|claim| claim.key.index).max();
    let (mut outputs, change) = outputs(pczt, account, highest.ok_or(PqError::InputCount)?)?;
    if let Some(notes) = ironwood {
        outputs.extend(shielding::check(account, pczt, notes)?);
    }
    // Quantum-Safe funds pay one other wallet, whatever its pool: public
    // recipients and an external Ironwood payment count together.
    require_single_external(&outputs)?;

    // Covers the Ironwood bundle too, except what the wallet adds after signing.
    let messages = signing_messages(pczt)?;
    if messages.len() != claims.len() {
        return Err(PqError::InputCount);
    }
    let mut coins = Vec::with_capacity(claims.len());
    for (claim, message) in claims.iter().zip(messages) {
        if commitment(&message.public_key)? != claim.commitment {
            return Err(PqError::NotOwned);
        }
        let key = claim.key;
        coins.push(PqCoin { key, message });
    }
    claims.extend(change);
    Ok(Spent {
        input_value,
        outputs,
        claims,
        signing: Signing::PqCoins(coins),
    })
}

fn map_parse(error: pczt::v3::Error) -> PqError {
    use pczt::v3::Error;
    match error {
        Error::WrongNetwork => PqError::WrongNetwork,
        Error::InvalidExpiryHeight => PqError::ExpiryOutOfRange,
        Error::Inactive => PqError::ExpiresBeforeActivation,
        Error::DuplicateInput
        | Error::InvalidPq(ParseError::NullPrevout | ParseError::DuplicatePrevout(_)) => {
            PqError::Outpoint
        }
        // `claim` refuses any scope but the external one, with the same error, so the
        // parser's own scope refusal is not reached.
        Error::InvalidPq(ParseError::InvalidKeyOrigin) | Error::UnsupportedKeyScope => {
            PqError::KeyOrigin
        }
        // Raised by `verify_spent_coins`, whose every refusal is a funding error.
        Error::CoinbaseTransparentOutput => PqError::Funding,
        Error::InvalidAmounts => PqError::Amounts,
        Error::InvalidVersion
        | Error::UnsupportedLockTime
        | Error::UnsupportedBundle
        | Error::InvalidSapling
        | Error::InvalidOrchard
        | Error::InvalidUserAddress
        | Error::MissingAnchor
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

/// Parses a funding transaction. Its size is already bounded, and the upstream
/// reader grows each collection only as it reads bytes for it.
fn funding(bytes: &[u8]) -> Result<Transaction, PqError> {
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

fn commitment(public_key: &[u8]) -> Result<[u8; 32], PqError> {
    single_key::commitment(ParameterSet::Bonsai, public_key).map_err(|_| PqError::Signing)
}

/// Accepts a key origin that names a key this account could derive.
fn claim(account: &PqAccount, origin: &KeyOrigin, commitment: [u8; 32]) -> Result<Claim, PqError> {
    let policy = PqKeyPolicy::first_slice();
    let network = account.params().network_type();
    let [coin_type, account_id, scope, index] = origin.path() else {
        return Err(PqError::KeyOrigin);
    };
    if *origin.seed_fingerprint() != account.seed_fingerprint
        || origin.zip_number() != ZIP_333
        || *coin_type != network.coin_type()
        || *account_id != account.account_index.value()
        || *scope != u32::from(PqKeyScope::External.code())
        || origin.scheme() != policy.scheme.code()
        || origin.mode() != policy.profile.code()
    {
        return Err(PqError::KeyOrigin);
    }
    // A key range excludes its end, so the last index cannot be derived.
    let index = PqKeyIndex::new(*index)
        .filter(|index| *index != PqKeyIndex::MAX)
        .ok_or(PqError::KeyOrigin)?;
    Ok(Claim {
        key: keys::origin(network, account.account_index, index),
        commitment,
    })
}

/// One post-quantum output of an ordinary round payment, as review shows it.
pub(crate) struct RoundPqOutput {
    pub(crate) address: String,
    pub(crate) value: u64,
    pub(crate) commitment: [u8; 32],
    /// Whether the output names one of this account's keys. Review cannot prove it.
    pub(crate) claimed_own_key: bool,
}

/// A key of this account that an ordinary round payment claims to pay. It carries no
/// authority: signing derives the key from the seed and refuses a false claim.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub struct PqOwnKeyClaim {
    index: u32,
    commitment: [u8; 32],
}

/// Reviews the post-quantum outputs of an ordinary round payment. An own key must be
/// the account's receiving key, exactly as for a move-in: no post-quantum coin is
/// spent, so no spent key bounds a higher index.
pub(crate) fn round_pq_outputs(
    pczt: &Pczt,
    account: &PqAccount,
) -> Result<(Vec<RoundPqOutput>, Vec<PqOwnKeyClaim>), PqError> {
    if !pczt.transparent().outputs().is_empty() || !pczt.transparent().inputs().is_empty() {
        return Err(PqError::Unsupported);
    }
    let (reviewed, claims) = outputs(pczt, account, PqKeyIndex::ZERO)?;
    if reviewed.len() != pczt.pq_transparent().outputs().len() {
        return Err(PqError::Unsupported);
    }
    let outputs = reviewed
        .iter()
        .zip(pczt.pq_transparent().outputs())
        .map(|(output, paid)| RoundPqOutput {
            address: output.address.clone(),
            value: output.value,
            commitment: *paid.txout().commitment(),
            claimed_own_key: output.claimed_own_key,
        })
        .collect();
    let claims = claims
        .into_iter()
        .map(|claim| PqOwnKeyClaim {
            index: u32::from(claim.key.index),
            commitment: claim.commitment,
        })
        .collect();
    Ok((outputs, claims))
}

/// Derives every claimed key from the seed and refuses any claim that it does not own.
pub fn prove_own_keys(
    seed: &[u8],
    account: &PqAccount,
    claims: &[PqOwnKeyClaim],
) -> Result<(), PqError> {
    if claims.is_empty() {
        return Ok(());
    }
    let network = account.params().network_type();
    let claims = claims
        .iter()
        .map(|claim| {
            let index = PqKeyIndex::new(claim.index).ok_or(PqError::KeyOrigin)?;
            Ok(Claim {
                key: keys::origin(network, account.account_index, index),
                commitment: claim.commitment,
            })
        })
        .collect::<Result<Vec<_>, PqError>>()?;
    let seed = SecretVec::new(seed.to_vec());
    prove_ownership(&seed, account, &claims)
}

/// Re-derives the key each claim names. Only that proves ownership.
fn prove_ownership(
    seed: &SecretVec<u8>,
    account: &PqAccount,
    claims: &[Claim],
) -> Result<(), PqError> {
    let own = keys::OwnSeed::new(seed, account)?;
    let mut proven: Vec<(PqKeyIndex, [u8; 32])> = Vec::new();
    for Claim {
        key,
        commitment: claimed,
    } in claims
    {
        let owned = match proven.iter().find(|(index, _)| *index == key.index) {
            Some((_, owned)) => *owned,
            None => {
                let owned = own.commitment(key.index)?;
                proven.push((key.index, owned));
                owned
            }
        };
        if owned != *claimed {
            return Err(PqError::NotOwned);
        }
    }
    Ok(())
}

fn outputs(
    pczt: &Pczt,
    account: &PqAccount,
    highest_spent: PqKeyIndex,
) -> Result<(Vec<PqReviewOutput>, Vec<Claim>), PqError> {
    let network = account.params().network_type();
    let (mut reviewed, mut change) = (Vec::new(), Vec::new());
    for output in pczt.transparent().outputs() {
        let address = match TransparentAddress::from_script_pubkey(output.script_pubkey())
            .ok_or(PqError::Unsupported)?
        {
            TransparentAddress::PublicKeyHash(hash) => {
                ZcashAddress::from_transparent_p2pkh(network, hash)
            }
            TransparentAddress::ScriptHash(hash) => {
                ZcashAddress::from_transparent_p2sh(network, hash)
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
        // Without a path it is a recipient. With one, the account's key must prove it.
        let own_key = if output.bip32_derivation().is_empty() {
            None
        } else {
            let script = Script::from(output.script_pubkey());
            Some(transparent_key::prove(
                account,
                output.bip32_derivation(),
                &script,
            )?)
        };
        reviewed.push(PqReviewOutput {
            kind: match own_key {
                Some(_) => PqOutputKind::TransparentChange,
                None => PqOutputKind::Transparent,
            },
            address,
            value: output.value().into_u64(),
            claimed_own_key: false,
            unusual_index: own_key.is_some_and(|key| key.unusual_index()),
        });
    }
    for output in pczt.pq_transparent().outputs() {
        let paid = output.txout();
        let ParameterSet::Bonsai = paid.parameters();
        let own = own_key(account, output)?;
        let claimed = own.is_some();
        if let Some(claim) = own {
            // A signed payment to an own PQ address can use no key index higher
            // than the highest one spent: restore watches barely past paid keys.
            if claim.key.index > highest_spent {
                return Err(PqError::KeyOrigin);
            }
            change.push(claim);
        }
        reviewed.push(PqReviewOutput {
            kind: PqOutputKind::PqTransparent,
            address: pq_lookup::encode(
                network,
                PqReceiver::new(PqScheme::Bonsai, *paid.commitment()),
            ),
            value: paid.value().into_u64(),
            claimed_own_key: claimed,
            unusual_index: false,
        });
    }
    if reviewed.iter().any(|output| output.value == 0) {
        return Err(PqError::Amounts);
    }
    Ok((reviewed, change))
}

/// The origin an output gives for one of this account's keys, if any. ZIP 374 tells a
/// signer to ignore origins it cannot derive from, so another seed's or another ZIP's are
/// skipped. Ours must name the very key the output pays; signing then derives it.
fn own_key(account: &PqAccount, output: &PqOutput) -> Result<Option<Claim>, PqError> {
    let mut own = None;
    for (public_key, origin) in output.key_origins() {
        if *origin.seed_fingerprint() != account.seed_fingerprint || origin.zip_number() != ZIP_333
        {
            continue;
        }
        if own.is_some() || !output.is_single_key_output_of(public_key) {
            return Err(PqError::KeyOrigin);
        }
        own = Some(claim(account, origin, *output.txout().commitment())?);
    }
    Ok(own)
}

/// Upstream computes each input's digest from the transaction's effects, which commit to
/// every spent coin. Declining to sign inside the callback keeps the signature out of
/// the PCZT.
fn signing_messages(pczt: &mut Pczt) -> Result<Vec<SigningMessage>, PqError> {
    let mut messages = Vec::new();
    pczt.sign_bonsai(|request| {
        if request.pq_input() != messages.len() {
            return Err(PqError::Malformed);
        }
        messages.push(SigningMessage {
            public_key: request.public_key().to_vec(),
            digest: *request.digest(),
            context: request.signing_context(),
        });
        Ok(None)
    })
    .map_err(|_| PqError::Malformed)?;
    Ok(messages)
}

fn review_hash(
    request: &PqTransparentRequest,
    review: &PqReview,
    signing: &Signing,
) -> Result<ReviewHash, PqError> {
    let length = |value: usize| u32::try_from(value).map_err(|_| PqError::ResourceLimit);
    let mut hash = Sha256::new();
    hash.update(vault_protocol::hash_domains::PQ_REVIEW);
    hash.update(request.request_digest().as_bytes());
    let (spend_kind, digests): (u8, Vec<_>) = match signing {
        Signing::PqCoins(coins) => (1, coins.iter().map(|coin| coin.message.digest).collect()),
        Signing::MoveIn(inputs) => (2, inputs.iter().map(move_in::Input::digest).collect()),
        // One approval covers what both transactions sign: A's inputs, then B's.
        Signing::LinkedTex(coins, child) => (
            3,
            coins
                .iter()
                .map(|coin| coin.message.digest)
                .chain([child.digest()])
                .collect(),
        ),
    };
    hash.update([spend_kind]);
    hash.update(length(digests.len())?.to_be_bytes());
    for digest in &digests {
        hash.update(digest);
    }
    hash.update(review.input_value.to_be_bytes());
    hash.update(review.fee.to_be_bytes());
    hash.update(review.expiry_height.to_be_bytes());
    // Bind the display policy as well as the underlying request and origins.
    hash.update([review.action() as u8]);
    hash.update(review.headline_value().to_be_bytes());
    hash.update(length(review.recipient_count())?.to_be_bytes());
    hash.update(review.kept_value().to_be_bytes());
    hash.update(review.total_leaving().to_be_bytes());
    hash.update(length(review.outputs.len())?.to_be_bytes());
    for output in &review.outputs {
        hash.update([output.kind as u8, output.role() as u8]);
        hash.update(output.value.to_be_bytes());
        hash.update(length(output.address.len())?.to_be_bytes());
        hash.update(output.address.as_bytes());
    }
    Ok(ReviewHash::new(hash.finalize().into()))
}

#[cfg(test)]
mod upstream_vectors {
    use zakura_pq_keys::PqProvisioningSigner as _;

    use super::*;

    /// Index, public key and commitment for account 0 of the public seed 00..1f, from the
    /// wallet recovery vectors at zakura-core/wallet-libraries baf6b11f
    /// (`librustzcash/zcash_client_backend/src/pq_transparent/bonsai_recovery_vectors.txt`,
    /// regular Bonsai). The rc.3 signer preserves these keys; Testnet and Regtest
    /// share them.
    const VECTORS: [(u32, &str, &str); 2] = [
        (
            0,
            "59affd5a6017040de78affbbbfbf0fa6e7e348b33d674ce52ac5d1bc5f75a3daf42b8dcaca7763e6",
            "6ae42241229eec55adbbbad833c7fbd1fb71a817f43fb4da53b4f38231eb701f",
        ),
        (
            3,
            "a3aac3f4eee00489d1969dbb654bbdfb03e302f1e626092754c83db6bbb3a411f8c7e834b864d7b2",
            "72c62c56ddb4f41fe367208521b234aca233494ad1df7888b2fc005491e68c99",
        ),
    ];

    fn hex(bytes: &[u8]) -> String {
        bytes.iter().map(|byte| format!("{byte:02x}")).collect()
    }

    #[test]
    fn keys_and_commitments_match_the_wallet_recovery_vectors() {
        let seed = SecretVec::new((0..32).collect());
        for (index, public_key, key_commitment) in VECTORS {
            let range = PqKeyIndex::new(index).unwrap()..PqKeyIndex::new(index + 1).unwrap();
            let (_, keys) = signer(&seed, network_parameters(NetworkId::Testnet))
                .unwrap()
                .provision_keys(AccountId::ZERO, PqKeyPolicy::first_slice(), range)
                .unwrap();
            assert_eq!(hex(&keys[0].public_key), public_key);
            assert_eq!(
                hex(&commitment(&keys[0].public_key).unwrap()),
                key_commitment
            );
        }
    }
}
