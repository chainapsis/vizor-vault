//! Vault-owned values. No wire, key, or proof types cross this boundary.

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
    TooLarge,
    InvalidWire,
    InvalidShape,
    InvalidExpiry,
    InvalidInput,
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
