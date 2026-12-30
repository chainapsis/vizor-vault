//! Vault-owned values. No upstream wire, key, or proof types cross this boundary.

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Network {
    Mainnet = 1,
    Testnet = 2,
    Regtest = 3,
}

#[derive(Debug, PartialEq, Eq)]
pub enum KeySwitchError {
    MainnetBlockedPendingAudit,
    InvalidKey,
    MissingChange,
    FeeBelowMinimum,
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

#[derive(Debug, PartialEq, Eq, Clone, Copy)]
pub enum KeySwitchMode {
    SelfUpgrade,
    PayAndUpgrade,
}

#[derive(Clone, PartialEq, Eq)]
pub struct ExternalOutput {
    pub address: String,
    pub amount_zat: u64,
    pub memo: Option<String>,
}

#[derive(PartialEq, Eq, Clone)]
pub struct Summary {
    pub network: Network,
    pub account: u32,
    pub expiry: u32,
    pub joinsplits: usize,
    pub orchard_spends: usize,
    pub input_value: u64,
    pub self_upgrade_only: bool,
    pub moved_to_new_keys_zat: u64,
    pub external_outputs: Vec<ExternalOutput>,
    pub total_leaving_zat: u64,
    pub fee: u64,
    pub rule_min_fee: u64,
    pub request_id: [u8; 32],
    pub sighash: [u8; 32],
}

impl Summary {
    pub fn mode(&self) -> KeySwitchMode {
        if self.self_upgrade_only {
            KeySwitchMode::SelfUpgrade
        } else {
            KeySwitchMode::PayAndUpgrade
        }
    }
}

pub(in crate::shielded_pq) struct Output {
    pub value: u64,
    pub internal: bool,
    pub recipient: Option<String>,
    pub memo: Option<Vec<u8>>,
    pub random_encryption_matches: bool,
}

pub(in crate::shielded_pq) struct Group {
    pub inputs: [u64; 10],
    pub nullifiers: [[u8; 32]; 10],
    pub declared_balance: i64,
}

pub(in crate::shielded_pq) struct Facts {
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
    pub total_leaving_zat: u64,
    pub fee: u64,
    pub request_id: [u8; 32],
    pub sighash: [u8; 32],
}

pub(in crate::shielded_pq) struct PaymentSplit {
    pub inputs: Vec<(u64, [u8; 32])>,
    pub declared_balance: i64,
    pub outputs: Vec<Output>,
}

pub(in crate::shielded_pq) struct PaymentFacts {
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
