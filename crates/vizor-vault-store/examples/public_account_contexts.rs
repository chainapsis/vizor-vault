//! Regenerates the public viewing contexts used by custody-free unit tests.
//! All seed inputs below are synthetic and have no funds.

use vizor_vault_core::NetworkId;
use zcash_address::unified::{Encoding, Fvk, Ufvk};
use zcash_protocol::consensus::{Network, Parameters as _};

fn main() {
    let mut contexts = serde_json::Map::new();
    for (network, label, params) in [
        (NetworkId::Mainnet, "mainnet", Network::MainNetwork),
        (NetworkId::Testnet, "testnet", Network::TestNetwork),
    ] {
        let mnemonic = bip39::Mnemonic::parse_in_normalized(
            bip39::Language::English,
            "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about",
        ).unwrap();
        let fixtures: [(&str, &[u8]); 7] = [
            (
                "native-payment",
                &bip39::Mnemonic::from_entropy(&[0; 32]).unwrap().to_seed(""),
            ),
            ("payment", &[0; 32]),
            ("foreign-payment", &[7; 32]),
            ("address", &[0x51; 64]),
            ("foreign-address", &[0x72; 64]),
            ("passphrase-base", &mnemonic.to_seed_normalized("")),
            (
                "passphrase-hidden",
                &mnemonic.to_seed_normalized("public-address-fixture"),
            ),
        ];
        let mut accounts = serde_json::Map::new();
        for (name, seed) in fixtures {
            let account =
                vizor_vault_store::synthetic_account::account_context(network, seed).unwrap();
            let ufvk = Ufvk::try_from_items(
                zcash_address::unified::Revision::R0,
                vec![
                    zcash_address::unified::Uitem::Data(Fvk::Orchard(account.orchard_fvk_bytes())),
                    zcash_address::unified::Uitem::Data(Fvk::Sapling(
                        account.sapling_dfvk().to_bytes(),
                    )),
                    zcash_address::unified::Uitem::Data(Fvk::P2pkh(
                        account.transparent_account_pubkey(),
                    )),
                ],
            )
            .unwrap()
            .encode(&params.network_type());
            let fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(seed).unwrap();
            accounts.insert(
                name.into(),
                serde_json::json!({
                    "canonical_ufvk": ufvk,
                    "seed_fingerprint": fingerprint.to_bytes(),
                }),
            );
        }
        contexts.insert(label.into(), accounts.into());
    }
    println!("{}", serde_json::to_string_pretty(&contexts).unwrap());
}
