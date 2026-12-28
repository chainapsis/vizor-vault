//! Hold the selected wallet read claim until the transient plaintext has been dropped.

use super::*;
use vizor_vault_store::multi_wallet::WalletPlaintext;

/// A fresh-root read claim. Its entropy is dropped BEFORE the final drain marker.
pub struct WalletRead {
    plaintext: WalletPlaintext,
    action: WalletAction,
    _marker: Arc<()>,
    _retirement: RetirementOnDrop,
}

pub fn read_selected(document: &VaultDocument) -> Result<WalletRead, MultiWalletError> {
    read_selected_for_network(document, None)
}

pub(crate) fn read_selected_for_network(
    document: &VaultDocument,
    token: Option<VaultNativeToken>,
) -> Result<WalletRead, MultiWalletError> {
    read_selected_scoped(
        document,
        token.map_or(ReadScope::Ordinary, ReadScope::Network),
        None,
    )
}

/// Only payload reads may use the exact submitted hidden-context intent.
/// Binding and mutation actions remain ordinary or network-scoped only.
pub(crate) fn read_selected_for_protected_intent(
    document: &VaultDocument,
    token: Option<VaultNativeToken>,
) -> Result<WalletRead, MultiWalletError> {
    let scope = match token {
        None => ReadScope::Ordinary,
        Some(token) => {
            let owner = healthy_lock().map_err(|_| MultiWalletError::StaleSelection)?;
            if network::permits_selected_read(&owner, &token) {
                ReadScope::Network(token)
            } else {
                ReadScope::Passphrase(token)
            }
        }
    };
    read_selected_scoped(document, scope, None)
}

pub(crate) fn read_selected_authorized(
    document: &VaultDocument,
    action: &WalletAction,
) -> Result<WalletRead, MultiWalletError> {
    read_selected_scoped(document, action.read_scope.clone(), Some(action))
}

// The native selected-document boundary only. Synchronous tests compare
// deltas on their own thread, including attempts that fail to reopen.
#[cfg(test)]
thread_local! {
    static REOPEN_ATTEMPTS: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}

#[cfg(test)]
pub(crate) fn reopen_attempts_on_this_thread() -> usize {
    REOPEN_ATTEMPTS.get()
}

fn read_selected_scoped(
    document: &VaultDocument,
    scope: ReadScope,
    expected: Option<&WalletAction>,
) -> Result<WalletRead, MultiWalletError> {
    let mut owner = healthy_lock().map_err(|_| MultiWalletError::StaleSelection)?;
    if !action_scope_is_current(&owner, &scope)
        || expected.is_some_and(|action| !matches_action(&owner, action))
        || owner.selection.wallet_worker.strong_count() != 0
    {
        return Err(MultiWalletError::StaleSelection);
    }
    let selected = owner
        .selection
        .wallet
        .as_ref()
        .ok_or(MultiWalletError::StaleSelection)?;
    let action = WalletAction {
        epoch: owner.selection.wallet_epoch,
        selection: selected.selection(),
        read_scope: scope,
        network: crate::selected_network(),
        activation: network::activation_epoch(),
        credential_method: selected.credential_method(),
    };
    #[cfg(test)]
    REOPEN_ATTEMPTS.set(REOPEN_ATTEMPTS.get() + 1);
    let plaintext = document.reopen(selected)?;
    let marker = Arc::new(());
    owner.selection.wallet_worker = Arc::downgrade(&marker);
    Ok(WalletRead {
        plaintext,
        action,
        _marker: marker,
        _retirement: RetirementOnDrop,
    })
}

impl WalletRead {
    pub fn is_current(&self) -> bool {
        action_is_current(&self.action)
    }
    pub fn with_material<T>(
        &self,
        body: impl FnOnce(&vizor_vault_store::native_vault::VaultMaterial) -> T,
    ) -> Result<T, MultiWalletError> {
        if !self.is_current() {
            return Err(MultiWalletError::StaleSelection);
        }
        let result = self
            .plaintext
            .with_material(crate::selected_network(), body)?;
        if !self.is_current() {
            return Err(MultiWalletError::StaleSelection);
        }
        Ok(result)
    }

    /// Existing signing primitives consume canonical Mainnet custody bytes in native memory
    /// only. This transient record is wallet material, never the protected root record.
    pub(crate) fn canonical_payload(&self) -> Result<Zeroizing<[u8; 80]>, MultiWalletError> {
        if !self.is_current() {
            return Err(MultiWalletError::StaleSelection);
        }
        let payload = self
            .plaintext
            .with_material(NetworkId::Mainnet, |material| material.protected_payload())?
            .map_err(|_| MultiWalletError::InvalidDocument)?;
        if !self.is_current() {
            return Err(MultiWalletError::StaleSelection);
        }
        Ok(payload)
    }
}
