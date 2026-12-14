#[path = "../current_account.rs"]
mod current_account;
use super::SigningAccountContext;
use super::context_key;
use super::support::context;
use pczt::{Pczt, roles::updater::Updater};
use serde_json::Value;
use vault_protocol::{Message, UrMessageType};

pub struct Fixture {
    pub manifest: &'static str,
    pub pairing: &'static [u8],
    pub pczts: &'static [&'static [u8]],
    pub signatures: &'static [&'static [u8]],
}

macro_rules! fixture {
    ($name:literal, $($index:literal),+) => { Fixture {
        manifest: include_str!(concat!("../../../fixtures/governance-v3/", $name, ".json")),
        pairing: include_bytes!(concat!("../../../fixtures/governance-v3/", $name, "-account-export.cbor")),
        pczts: &[$(include_bytes!(concat!("../../../fixtures/governance-v3/", $name, "-", $index, ".pczt"))),+],
        signatures: &[$(include_bytes!(concat!("../../../fixtures/governance-v3/", $name, "-", $index, ".signature.bin"))),+],
    } };
}

pub const FIXTURES: [Fixture; 8] = [
    fixture!("mainnet-1", "0"),
    fixture!("mainnet-5", "0"),
    fixture!("mainnet-6", "0", "1"),
    fixture!("mainnet-10", "0", "1"),
    fixture!("testnet-1", "0"),
    fixture!("testnet-5", "0"),
    fixture!("testnet-6", "0", "1"),
    fixture!("testnet-10", "0", "1"),
];

pub fn account(fixture: &Fixture) -> SigningAccountContext {
    let current = current_account::encoded(fixture.pairing);
    let Message::AccountExport(export) =
        Message::decode_for_ur_type(UrMessageType::Account.as_str(), &current).unwrap()
    else {
        panic!("pinned fixture must be a canonical account export");
    };
    assert_eq!(
        Message::AccountExport(export.clone()).encode().unwrap(),
        current
    );
    SigningAccountContext::from_account_export(&export).unwrap()
}

pub fn decorate(fixture: &Fixture, i: usize) -> Vec<u8> {
    let manifest: Value = serde_json::from_str(fixture.manifest).unwrap();
    let value = context(&manifest, &manifest["bundles"][i])
        .encode()
        .unwrap();
    Updater::new(Pczt::parse(fixture.pczts[i]).unwrap())
        .update_global_with(|mut global| {
            global.set_proprietary(context_key().into(), value);
        })
        .finish()
        .serialize()
        .unwrap()
}
