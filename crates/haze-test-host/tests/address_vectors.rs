//! Frozen receive-address vectors.
//!
//! Regenerate intentionally with:
//! `UPDATE_RECEIVE_ADDRESS_VECTORS=1 cargo test -p haze-test-host --test address_vectors`.

use std::{env, fs, path::PathBuf};

use haze_core::{
    AddressScope, Error, NetworkId, derive_orchard_only_address, validate_orchard_only_address,
};
use orchard::keys::{FullViewingKey, Scope, SpendingKey};
use serde::{Deserialize, Serialize};
use zcash_keys::address::UnifiedAddress;
use zcash_protocol::consensus::{NetworkConstants, Parameters, TEST_NETWORK};
use zip32::AccountId;

const SYNTHETIC_SEED: [u8; 32] = [0x53; 32];
const DIFFERENT_SEED: [u8; 32] = [0x45; 32];
const UPDATE_ENV: &str = "UPDATE_RECEIVE_ADDRESS_VECTORS";

#[derive(Debug, Deserialize, PartialEq, Eq, Serialize)]
struct AddressVectors {
    schema_version: u32,
    synthetic_only: bool,
    derivation: Derivation,
    valid: Vec<ValidVector>,
    invalid: Vec<InvalidVector>,
}

#[derive(Debug, Deserialize, PartialEq, Eq, Serialize)]
struct Derivation {
    seed_hex: String,
    network: String,
    account_index: u32,
    implementation: String,
    baseline_manifest: String,
}

#[derive(Debug, Deserialize, PartialEq, Eq, Serialize)]
struct ValidVector {
    name: String,
    address: String,
    scope: String,
    diversifier_index: [u8; 11],
}

#[derive(Debug, Deserialize, PartialEq, Eq, Serialize)]
struct InvalidVector {
    name: String,
    address: String,
    validation_network: String,
    validation_seed: String,
    expected_error: String,
    expected_message: String,
}

fn root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../..")
}

fn orchard_only_address(network: &impl Parameters, receiver: orchard::Address) -> String {
    UnifiedAddress::from_receivers(Some(receiver), None, None)
        .expect("an Orchard receiver forms a unified address")
        .encode(network)
}

fn account_address(account: AccountId, scope: Scope, index: u32) -> String {
    let sk = SpendingKey::from_zip32_seed(
        &SYNTHETIC_SEED,
        TEST_NETWORK.network_type().coin_type(),
        account,
    )
    .expect("synthetic spending key is valid");
    orchard_only_address(
        &TEST_NETWORK,
        FullViewingKey::from(&sk).address_at(index, scope),
    )
}

fn vectors() -> AddressVectors {
    let default = derive_orchard_only_address(NetworkId::Testnet, &SYNTHETIC_SEED, [0; 11])
        .expect("derive default address");
    let rotating_42 = derive_orchard_only_address(
        NetworkId::Testnet,
        &SYNTHETIC_SEED,
        [42, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    )
    .expect("derive rotating address 42");
    let rotating_7 = derive_orchard_only_address(
        NetworkId::Testnet,
        &SYNTHETIC_SEED,
        [7, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    )
    .expect("derive rotating address 7");
    let internal_1 = account_address(AccountId::ZERO, Scope::Internal, 1);
    let account_1 = account_address(AccountId::try_from(1).unwrap(), Scope::External, 0);
    let different_seed = derive_orchard_only_address(NetworkId::Testnet, &DIFFERENT_SEED, [0; 11])
        .expect("derive different-seed address");
    let mainnet = derive_orchard_only_address(NetworkId::Mainnet, &SYNTHETIC_SEED, [0; 11])
        .expect("derive mainnet address");

    AddressVectors {
        schema_version: 1,
        synthetic_only: true,
        derivation: Derivation {
            seed_hex: hex::encode(SYNTHETIC_SEED),
            network: "testnet".to_owned(),
            account_index: 0,
            // This is the frozen vector's historical implementation label.
            implementation:
                "seal-core + zakura-orchard 2.0.0 + zakura-keys 2.0.0".to_owned(),
            baseline_manifest: "fixtures/baseline/manifest.json".to_owned(),
        },
        valid: vec![
            ValidVector {
                name: "default_external_0".to_owned(),
                address: default,
                scope: "external".to_owned(),
                diversifier_index: [0; 11],
            },
            ValidVector {
                name: "rotating_external_42".to_owned(),
                address: rotating_42,
                scope: "external".to_owned(),
                diversifier_index: [42, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
            },
            ValidVector {
                name: "rotating_external_7".to_owned(),
                address: rotating_7,
                scope: "external".to_owned(),
                diversifier_index: [7, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
            },
            ValidVector {
                name: "internal_1".to_owned(),
                address: internal_1,
                scope: "internal".to_owned(),
                diversifier_index: [1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
            },
        ],
        invalid: vec![
            invalid(
                "different_seed",
                different_seed,
                "testnet",
                "synthetic_0x53",
                "address_not_owned",
                "the address is not owned by account 0",
            ),
            invalid(
                "different_account_1",
                account_1,
                "testnet",
                "synthetic_0x53",
                "address_not_owned",
                "the address is not owned by account 0",
            ),
            invalid(
                "different_network_mainnet",
                mainnet,
                "testnet",
                "synthetic_0x53",
                "invalid_address",
                "invalid address",
            ),
            invalid(
                "transparent_p2pkh",
                "tmHQF7bVtsvvFHtLjR2SWUAhKQTSbpNozsc".to_owned(),
                "testnet",
                "synthetic_0x53",
                "unsupported_receiver_set",
                "the address is not Orchard-only",
            ),
            invalid(
                "sapling",
                "ztestsapling12df4x56n2df4x56n2df4x56n2df4x56n2df4x56n2df4x56n2df4x56n2df4x56n2df4xd83uwf".to_owned(),
                "testnet",
                "synthetic_0x53",
                "unsupported_receiver_set",
                "the address is not Orchard-only",
            ),
            invalid(
                "tex",
                "textest1tpv9skzctpv9skzctpv9skzctpv9skzc4guaaq".to_owned(),
                "testnet",
                "synthetic_0x53",
                "unsupported_receiver_set",
                "the address is not Orchard-only",
            ),
            invalid(
                "unknown_receiver_ua",
                "utest1jjcq9ep6yw0hy6z5r0cc0ujl4m9kdapf8yxcuaqkmkwggfa2xfku2lp77upysduxmgkp3dv8z4p3wycgc77j82qlc9ymk".to_owned(),
                "testnet",
                "synthetic_0x53",
                "unsupported_receiver_set",
                "the address is not Orchard-only",
            ),
            invalid(
                "orchard_plus_transparent_ua",
                "utest1283mlqzrwz27qrrel7zesvp6fqpkr5xm2f2sqp3y4fr48wj74zkdcye0fph3vgyaz62txhwa3tjtwkg4cczrk3ue6uecmgk5jfahucxcs0ugqlnaww6wmm2aq0pnsppn6hd87df9rv9".to_owned(),
                "testnet",
                "synthetic_0x53",
                "unsupported_receiver_set",
                "the address is not Orchard-only",
            ),
            invalid(
                "orchard_plus_sapling_ua",
                "utest1p4enu98xha9x22qngy7sjfqt9yqssuy3gn7ugezv7kyf6gf0kfgdsnedekz8lvdxtklen8pn44q8phj78aqyafnx263yl97hxv48k9sexva32jwjqq9k6pwm92vf0h8nv0kzv3apwgzfr0dcrhzuztsdmkncr6mwymw79c824yphpa9t".to_owned(),
                "testnet",
                "synthetic_0x53",
                "unsupported_receiver_set",
                "the address is not Orchard-only",
            ),
            invalid(
                "orchard_plus_unknown_ua",
                "utest1skysm4c8nhp3xd5nl6t07wnr3pq3qjgjaj6jzpj069dh2ulkcatxa83dr5qj8wv82ea699g53mz7ze62g2vednaqegf0253lqkyglvktp3l0h5nu5ay3yx0krvxs3dfy6tfqj5xtk3fz8yt7lj3f3tel904fmvsgkulj4".to_owned(),
                "testnet",
                "synthetic_0x53",
                "unsupported_receiver_set",
                "the address is not Orchard-only",
            ),
        ],
    }
}

fn invalid(
    name: &str,
    address: String,
    validation_network: &str,
    validation_seed: &str,
    expected_error: &str,
    expected_message: &str,
) -> InvalidVector {
    InvalidVector {
        name: name.to_owned(),
        address,
        validation_network: validation_network.to_owned(),
        validation_seed: validation_seed.to_owned(),
        expected_error: expected_error.to_owned(),
        expected_message: expected_message.to_owned(),
    }
}

fn error_name(error: &Error) -> &'static str {
    match error {
        Error::InvalidAddress => "invalid_address",
        Error::UnsupportedReceiverSet => "unsupported_receiver_set",
        Error::AddressNotOwned => "address_not_owned",
        other => panic!("unexpected address error: {other}"),
    }
}

#[test]
fn frozen_receive_address_vectors_match_core_validation() {
    let expected = vectors();
    let fixture = root().join("fixtures/receive-addresses.json");

    if env::var(UPDATE_ENV).as_deref() == Ok("1") {
        let mut json = serde_json::to_string_pretty(&expected).unwrap();
        json.push('\n');
        fs::write(&fixture, json).unwrap();
    }

    let frozen: AddressVectors =
        serde_json::from_slice(&fs::read(&fixture).expect("read frozen address vectors")).unwrap();
    assert_eq!(frozen, expected, "regenerate with {UPDATE_ENV}=1");

    for vector in &frozen.valid {
        let ownership =
            validate_orchard_only_address(NetworkId::Testnet, &vector.address, &SYNTHETIC_SEED)
                .unwrap_or_else(|error| panic!("{}: {error}", vector.name));
        assert_eq!(ownership.diversifier_index, vector.diversifier_index);
        assert_eq!(
            ownership.scope,
            match vector.scope.as_str() {
                "external" => AddressScope::External,
                "internal" => AddressScope::Internal,
                scope => panic!("unexpected scope {scope}"),
            }
        );
    }

    for vector in &frozen.invalid {
        let network = match vector.validation_network.as_str() {
            "testnet" => NetworkId::Testnet,
            "mainnet" => NetworkId::Mainnet,
            network => panic!("unexpected network {network}"),
        };
        let seed = match vector.validation_seed.as_str() {
            "synthetic_0x53" => &SYNTHETIC_SEED,
            "different_0x45" => &DIFFERENT_SEED,
            seed => panic!("unexpected seed {seed}"),
        };
        let error =
            validate_orchard_only_address(network, &vector.address, seed).expect_err(&vector.name);
        assert_eq!(error_name(&error), vector.expected_error, "{}", vector.name);
        assert_eq!(
            error.to_string(),
            vector.expected_message,
            "{}",
            vector.name
        );
    }
}
