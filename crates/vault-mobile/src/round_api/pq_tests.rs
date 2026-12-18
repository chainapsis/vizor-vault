use super::fixture_tests::{InstalledSelection, public_bip39_vault};
use super::tests::install_one_time_testnet_selection as install_testnet;
use super::*;
use crate::VaultMobileBuffer;
use vault_test_host::pq_wallet::{Output, PqWallet, SEND_VALUE, Unsigned};
/// Already in NFKD, so the wallet and the vault derive the same seed from it.
pub(in crate::round_api) const HIDDEN: &str = "Cafe\u{301}";
pub(in crate::round_api) fn wallet() -> PqWallet {
    PqWallet::public("").unwrap()
}

/// Two ordinary coins to the wallet's own post-quantum key, with change to the first.
pub(in crate::round_api) fn move_in(wallet: &PqWallet) -> Unsigned {
    let mut payment = wallet.move_in(2).unwrap();
    payment.outputs.push(Output {
        to: wallet.own_address(0, 0).unwrap(),
        value: Some(SEND_VALUE),
        origin: None,
    });
    wallet.build(&payment).unwrap()
}
pub(in crate::round_api) fn move_out(wallet: &PqWallet) -> Unsigned {
    wallet.build(&wallet.move_out(0, 0).unwrap()).unwrap()
}

/// A coin to the wallet's own shielded address.
pub(in crate::round_api) fn shielding(wallet: &PqWallet) -> Unsigned {
    wallet.build(&wallet.shield().unwrap()).unwrap()
}

/// A good request of each kind.
pub(in crate::round_api) fn testnet_account(passphrase: Option<&str>) -> AccountCommitment {
    account_for(NetworkId::Testnet, passphrase)
}

pub(in crate::round_api) fn account_for(
    network: NetworkId,
    passphrase: Option<&str>,
) -> AccountCommitment {
    let material = public_bip39_vault(network);
    match passphrase {
        None => material.account_export(),
        Some(passphrase) => {
            let passphrase = vault_store::passphrase::NativePassphrase::from_utf8(Zeroizing::new(
                passphrase.as_bytes().to_vec(),
            ))
            .unwrap();
            material.account_export_with_passphrase(&passphrase)
        }
    }
    .unwrap()
    .account_commitment
}

/// Opens the hidden vault as native code does.
pub(in crate::round_api) fn open_hidden_vault(selection: &InstalledSelection) {
    let begun = crate::vault_passphrase_context_begin();
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    // SAFETY: The passphrase and the public record remain readable for each call.
    unsafe {
        assert_eq!(
            crate::vault_passphrase_context_submit(
                begun.context.clone(),
                HIDDEN.as_ptr(),
                HIDDEN.len(),
                HIDDEN.as_ptr(),
                HIDDEN.len(),
            ),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            crate::vault_custody_passphrase_context_prepare(
                begun.context.clone(),
                selection.payload.as_ptr(),
                selection.payload.len(),
            ),
            VaultNativeStatus::Ok
        );
    }
    assert_eq!(
        crate::vault_passphrase_context_commit(begun.context),
        VaultNativeStatus::Ok
    );
}
pub(in crate::round_api) fn take(buffer: VaultMobileBuffer) -> Vec<u8> {
    // SAFETY: The buffer was returned by the library, is copied here, and is
    // freed exactly once.
    unsafe {
        let bytes = std::slice::from_raw_parts(buffer.data, buffer.len).to_vec();
        crate::vault_mobile_free(buffer);
        bytes
    }
}
pub(in crate::round_api) fn assert_retired() {
    assert!(matches!(
        OWNER.get().unwrap().lock().unwrap().state,
        SessionState::Idle
    ));
    let viewing = viewing_api::owner().lock().unwrap();
    assert!(viewing.round.accepted.is_none() && viewing.round.closing.is_none());
    assert_eq!(viewing.round.worker_count(), 0);
    drop(viewing);
    let neutral = crate::vault_unified_scan_begin();
    assert_eq!(neutral.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_native_cancel_handle(neutral.lease),
        VaultNativeStatus::Ok
    );
}

pub(in crate::round_api) fn install_on(network: NetworkId) -> InstalledSelection {
    let selection = match network {
        NetworkId::Mainnet => fixture_tests::install_base_selection(),
        NetworkId::Testnet => install_testnet(),
    };
    assert_eq!(crate::selected_network(), network);
    selection
}
