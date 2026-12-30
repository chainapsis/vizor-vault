//! Public viewing-only address vectors through the current address verifier.
use orchard::keys::{FullViewingKey, Scope, SpendingKey};
use vizor_vault_core::{
    NetworkId,
    address_check::{AddressCheckError, AddressVerdict, verify_address},
};
use zcash_keys::address::UnifiedAddress;
use zcash_protocol::consensus::Network;
use zip32::AccountId;

const PUBLIC_SEED: [u8; 32] = [0x53; 32];
fn address(
    network: NetworkId,
    seed: &[u8],
    account: AccountId,
    scope: Scope,
    index: u32,
) -> String {
    let params = match network {
        NetworkId::Mainnet => Network::MainNetwork,
        NetworkId::Testnet => Network::TestNetwork,
    };
    let key = SpendingKey::from_zip32_seed(
        seed,
        match network {
            NetworkId::Mainnet => 133,
            NetworkId::Testnet => 1,
        },
        account,
    )
    .unwrap();
    UnifiedAddress::from_receivers(
        Some(FullViewingKey::from(&key).address_at(index, scope)),
        None,
        None,
        None,
        None,
    )
    .unwrap()
    .encode(&params)
}
#[test]
fn public_external_and_internal_addresses_keep_their_exact_derivation_and_verdict() {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        let context =
            vizor_vault_store::synthetic_account::account_context(network, &PUBLIC_SEED).unwrap();
        for index in [0u32, 7, 42, u32::MAX] {
            let external = address(
                network,
                &PUBLIC_SEED,
                AccountId::ZERO,
                Scope::External,
                index,
            );
            let mut diversifier = [0u8; 11];
            diversifier[..4].copy_from_slice(&index.to_le_bytes());
            assert_eq!(context.orchard_receive_address(diversifier), external);
            assert_eq!(
                verify_address(&context, &external, |_| true)
                    .unwrap()
                    .verdict(),
                AddressVerdict::OwnedReceive
            );
            let internal = address(
                network,
                &PUBLIC_SEED,
                AccountId::ZERO,
                Scope::Internal,
                index,
            );
            assert_eq!(
                verify_address(&context, &internal, |_| true)
                    .unwrap()
                    .verdict(),
                AddressVerdict::OwnedChange
            );
        }
    }
}
#[test]
fn public_address_checks_keep_account_network_and_input_bounds() {
    let context =
        vizor_vault_store::synthetic_account::account_context(NetworkId::Testnet, &PUBLIC_SEED)
            .unwrap();
    for other in [
        address(
            NetworkId::Testnet,
            &[0x45; 32],
            AccountId::ZERO,
            Scope::External,
            0,
        ),
        address(
            NetworkId::Testnet,
            &PUBLIC_SEED,
            AccountId::try_from(1).unwrap(),
            Scope::External,
            0,
        ),
    ] {
        assert_eq!(
            verify_address(&context, &other, |_| true)
                .unwrap()
                .verdict(),
            AddressVerdict::Foreign
        );
    }
    let mainnet = address(
        NetworkId::Mainnet,
        &PUBLIC_SEED,
        AccountId::ZERO,
        Scope::External,
        0,
    );
    assert_eq!(
        verify_address(&context, &mainnet, |_| true)
            .unwrap()
            .verdict(),
        AddressVerdict::WrongNetwork
    );
    assert!(matches!(
        verify_address(&context, "not an address", |_| true),
        Err(AddressCheckError::NotAdmitted)
    ));
    assert!(matches!(
        verify_address(
            &context,
            &"u".repeat(vizor_vault_core::MAX_REVIEW_ADDRESS_BYTES + 1),
            |_| true
        ),
        Err(AddressCheckError::ResourceLimit)
    ));
    assert!(matches!(
        verify_address(&context, &context.orchard_receive_address([0; 11]), |_| {
            false
        }),
        Err(AddressCheckError::Cancelled)
    ));
}
