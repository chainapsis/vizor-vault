//! Import one Vault account from its animated QR code.

use std::time::Instant;

use vizor_vault_core::signing_account::SigningAccountContext;
use vizor_vault_protocol::{
    AccountExport, Message, MessageKind, NetworkId, QrReassembler, ReceiveStatus,
};

use crate::Error;

// ANCHOR: paired_account
/// A Vault account that passed every check. Store the viewing key as private
/// wallet data and never log it.
pub struct PairedAccount {
    context: SigningAccountContext,
    quantum_safe_key: Option<[u8; 40]>,
}

impl PairedAccount {
    pub fn admit(export: AccountExport, wallet_network: NetworkId) -> Result<Self, Error> {
        if export.network != wallet_network {
            return Err(Error::WrongNetwork);
        }
        // Recomputes the commitment and accepts only a canonical viewing key
        // with Orchard, Sapling and transparent parts for account zero.
        let context = SigningAccountContext::from_account_export(&export)
            .map_err(|_| Error::InvalidAccount)?;
        // Importing the account does not check who signed the post-quantum key.
        let quantum_safe_key = context
            .verified_quantum_safe_key()
            .map_err(|_| Error::InvalidQuantumSafeKey)?;
        Ok(Self {
            context,
            quantum_safe_key,
        })
    }
}
// ANCHOR_END: paired_account

impl PairedAccount {
    pub fn context(&self) -> &SigningAccountContext {
        &self.context
    }

    pub fn network(&self) -> NetworkId {
        self.context.account_export().network
    }

    /// The post-quantum receiving key at index 0, if the user shared it.
    pub fn quantum_safe_key(&self) -> Option<&[u8; 40]> {
        self.quantum_safe_key.as_ref()
    }
}

// ANCHOR: account_scanner
pub struct AccountScanner {
    reassembler: QrReassembler,
    started: Instant,
    wallet_network: NetworkId,
}

impl AccountScanner {
    pub fn new(wallet_network: NetworkId) -> Self {
        Self {
            reassembler: QrReassembler::new_for(MessageKind::Account),
            started: Instant::now(),
            wallet_network,
        }
    }

    /// Pass the raw bytes of every decoded QR code. Returns `None` until the
    /// whole account has arrived.
    pub fn receive(&mut self, frame: &[u8]) -> Result<Option<PairedAccount>, Error> {
        match self.reassembler.receive(frame, self.started.elapsed())? {
            ReceiveStatus::Complete(Message::AccountExport(export)) => {
                PairedAccount::admit(export, self.wallet_network).map(Some)
            }
            ReceiveStatus::Complete(_) => Err(Error::Protocol),
            ReceiveStatus::Incomplete { .. } | ReceiveStatus::Duplicate { .. } => Ok(None),
        }
    }
}
// ANCHOR_END: account_scanner
