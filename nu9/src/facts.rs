//! Vault-owned values. No upstream wire, key, or proof types cross this boundary.

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Network {
    Mainnet,
    Testnet,
    Regtest,
}

#[derive(Debug, PartialEq, Eq)]
pub enum KeySwitchError {
    MainnetBlockedPendingAudit,
    InvalidKey,
    InvalidBinding,
    AddressMismatch,
    TooLarge,
    InvalidWire,
    InvalidShape,
    InvalidExpiry,
    InvalidInput,
    InvalidInputRange,
    InvalidMemo,
    DuplicateNullifier,
    NullifierMismatch,
    ExternalRecipient,
    NonEmptyMemo,
    HybridNotSupported,
    OutputMismatch,
    BalanceMismatch,
    CommitmentMismatch,
    FeeExceedsMinimum,
    ReviewChanged,
    ProofFailed,
    SigningFailed,
}

#[derive(Debug, PartialEq, Eq, Clone)]
pub struct Summary {
    pub network: Network,
    pub account: u32,
    pub expiry: u32,
    pub joinsplits: usize,
    pub orchard_spends: usize,
    pub input_value: u64,
    pub switched_value: u64,
    pub fee: u64,
    pub rule_min_fee: u64,
    pub request_id: [u8; 32],
    pub sighash: [u8; 32],
}

pub(crate) struct Output {
    pub value: u64,
    pub internal: bool,
    pub empty_memo: bool,
    pub random_encryption_matches: bool,
}

pub(crate) struct Group {
    pub inputs: [u64; 10],
    pub nullifiers: [[u8; 32]; 10],
    pub declared_balance: i64,
}

pub(crate) struct Facts {
    pub network: Network,
    pub account: u32,
    pub expiry: u32,
    pub splits: Vec<(Group, [Output; 2])>,
    pub spends: Vec<Group>,
    pub ironwood_delta: i64,
    pub orchard_delta: i64,
    pub fee: u64,
    pub rule_min_fee: u64,
    pub commitment: [u8; 64],
    pub declared_commitment: [u8; 64],
    pub request_id: [u8; 32],
    pub sighash: [u8; 32],
}

/// The existing account export supplies these trusted values. Derive the
/// compressed child key from that account's transparent viewing key.
pub struct AccountBinding {
    pub account_commitment: [u8; 32],
    pub seed_fingerprint: [u8; 32],
    pub transparent_external_zero: [u8; 33],
}

/// Fixed-size extension. Neither the material nor the signature is logged.
pub struct ShieldedExport {
    pub bonsai_lite_pk: [u8; 36],
    pub trapdoor_secret: [u8; 32],
    pub binding_signature: [u8; 64],
}

impl Drop for ShieldedExport {
    fn drop(&mut self) {
        use zeroize::Zeroize;
        self.bonsai_lite_pk.zeroize();
        self.trapdoor_secret.zeroize();
        self.binding_signature.zeroize();
    }
}

#[derive(PartialEq, Eq)]
pub struct ReceiveAddresses {
    pub external: [u8; 43],
    pub internal: [u8; 43],
}

#[derive(Clone, PartialEq, Eq)]
pub struct PaymentSummary {
    pub network: Network,
    pub account: u32,
    pub expiry: u32,
    pub joinsplits: usize,
    pub total_inputs: u16,
    pub input_value: u64,
    pub recipient: String,
    pub amount: u64,
    pub memo: Option<String>,
    pub change: u64,
    pub fee: u64,
    pub request_id: [u8; 32],
    pub sighash: [u8; 32],
}

pub(crate) struct PaymentOutput {
    pub value: u64,
    pub internal: bool,
    pub recipient: Option<String>,
    pub memo: Option<Vec<u8>>,
    pub random_encryption_matches: bool,
}

pub(crate) struct PaymentSplit {
    pub inputs: Vec<(u64, [u8; 32])>,
    pub declared_balance: i64,
    pub outputs: Vec<PaymentOutput>,
}

pub(crate) struct PaymentFacts {
    pub network: Network,
    pub account: u32,
    pub public: [u8; 36],
    pub expiry: u32,
    pub splits: Vec<PaymentSplit>,
    pub ironwood_delta: i64,
    pub fee: u64,
    pub rule_min_fee: u64,
    pub request_id: [u8; 32],
    pub sighash: [u8; 32],
}
