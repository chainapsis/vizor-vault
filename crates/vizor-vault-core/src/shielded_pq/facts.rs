//! Vault-owned values. No upstream wire, key, or proof types cross this boundary.

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Network {
    Mainnet = 1,
    Testnet = 2,
    Regtest = 3,
}

#[derive(Debug, PartialEq, Eq)]
pub enum KeySwitchError {
    InvalidKey,
    MissingChange,
    ZeroFee,
    TooLarge,
    InvalidWire,
    InvalidShape,
    UnsupportedConsensusBranch,
    ConsensusBranchExpiry,
    ExpiryOutOfRange,
    UnsupportedCoins,
    NetworkMismatch,
    WrongAccount,
    InvalidInput,
    InvalidInputRange,
    InvalidMemo,
    DuplicateNullifier,
    SighashMismatch,
    ExternalRecipient,
    NonEmptyMemo,
    HybridNotSupported,
    OutputMismatch,
    BalanceMismatch,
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
    pub orchard_released_zat: u64,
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

pub(super) struct Output {
    pub value: u64,
    pub recipient: Option<String>,
    pub hybrid: bool,
    pub is_padding: bool,
    pub memo: Option<Vec<u8>>,
}

pub(super) struct Group {
    pub inputs: [u64; 10],
    pub nullifiers: [[u8; 32]; 10],
    pub balance: i64,
}

pub(super) struct Facts {
    pub network: Network,
    pub account: u32,
    pub expiry: u32,
    pub splits: Vec<Split>,
    pub spends: Vec<Group>,
    pub fee: u64,
    pub rule_min_fee: u64,
    pub commitment: [u8; 64],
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
    pub rule_min_fee: u64,
    pub input_value: u64,
    pub recipient: String,
    pub amount: u64,
    pub split_amounts_zat: Vec<u64>,
    pub memo: Option<String>,
    pub change: u64,
    pub total_leaving_zat: u64,
    pub fee: u64,
    pub hybrid_encrypted: bool,
    pub request_id: [u8; 32],
    pub sighash: [u8; 32],
}

pub(super) struct Split {
    pub inputs: Vec<(u64, [u8; 32])>,
    pub outputs: Vec<Output>,
}

impl Split {
    // Bounds and money ranges are checked while reconstructing the notes.
    pub(super) fn released(&self) -> u64 {
        let inputs: u64 = self.inputs.iter().map(|(value, _)| value).sum();
        let outputs = self.outputs.iter().map(|output| output.value).sum();
        inputs.saturating_sub(outputs)
    }
}

pub(super) struct PaymentFacts {
    pub network: Network,
    pub account: u32,
    pub public: [u8; 36],
    pub expiry: u32,
    pub splits: Vec<Split>,
    pub fee: u64,
    pub rule_min_fee: u64,
    pub request_id: [u8; 32],
    pub sighash: [u8; 32],
}
