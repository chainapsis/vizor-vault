//! Helpers shared by the Bonsai integration tests: the public test wallet, the account
//! that viewing data describes for it, and byte edits on an exported PCZT.

use vault_core::bonsai::PqAccount;
use vault_protocol::{AccountCommitment, NetworkId, RequestId, SigningRequest};
use vault_test_host::pq_wallet::PqWallet;

pub const NETWORKS: [NetworkId; 2] = [NetworkId::Mainnet, NetworkId::Testnet];
pub const COMMITMENT: AccountCommitment = AccountCommitment::new([7; 32]);

pub fn wallet() -> PqWallet {
    PqWallet::public("").unwrap()
}

/// The same public words with a passphrase: another seed.
pub fn other_wallet() -> PqWallet {
    PqWallet::public("other").unwrap()
}

/// What viewing data says about the wallet's account.
pub fn account() -> PqAccount {
    PqAccount {
        account_index: vault_protocol::VaultAccountIndex::SELECTED,
        network: NetworkId::Testnet,
        commitment: COMMITMENT,
        seed_fingerprint: wallet().origin(0).unwrap().seed_fingerprint,
        transparent_account: wallet().account_public_key().unwrap(),
        orchard_viewing_key: wallet().orchard_viewing_key().unwrap(),
    }
}

/// Derive the real public account export independently of the PQ host's key helpers.
pub fn selected(network: NetworkId) -> (PqWallet, PqAccount) {
    selected_with(network, "")
}

/// The same for the account that `passphrase` selects.
pub fn selected_with(network: NetworkId, passphrase: &str) -> (PqWallet, PqAccount) {
    let wallet = PqWallet::public_on(network, passphrase).unwrap();
    let export = vault_test_host::round_fixture::account_from_seed(network, wallet.seed()).unwrap();
    let context = vault_core::AccountContext::from_account_export(&export).unwrap();
    let account = PqAccount {
        account_index: context.account_index(),
        network,
        commitment: export.account_commitment,
        seed_fingerprint: *export.seed_fingerprint.as_bytes(),
        transparent_account: context.transparent_account_pubkey(),
        orchard_viewing_key: context.orchard_fvk_bytes(),
    };
    assert!(account.transparent_account == wallet.account_public_key().unwrap());
    assert!(account.orchard_viewing_key == wallet.orchard_viewing_key().unwrap());
    (wallet, account)
}

pub fn validate(
    wallet: &PqWallet,
    network: NetworkId,
    bytes: &[u8],
) -> vault_core::spend::ValidatedSpend {
    use vault_core::{
        signing_account::SigningAccountContext,
        spend::{SpendPolicy, SpendScope},
    };
    let export = vault_test_host::round_fixture::account_from_seed(network, wallet.seed()).unwrap();
    let context = SigningAccountContext::from_account_export(&export).unwrap();
    let request = SigningRequest::new(
        RequestId::new([9; 32]),
        network,
        export.account_commitment,
        bytes.to_vec(),
    )
    .unwrap();
    context
        .validate_member(
            SpendPolicy::provisional_exact(network, vault_core::SupportedConsensusBranch::Nu8),
            &request,
            SpendScope::Single,
        )
        .unwrap()
}
