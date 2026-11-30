//! Public, deterministic component oracle from the upstream owner APIs.
//! This host-only test never generates a proof or calls the local adapter.

use std::{fs, io::Write, path::PathBuf};

use orchard::{
    circuit::composition::witness::{
        NonIdentityPallasPoint, NoteCommitTrapdoor, NotePsi, NullifierDerivingKey,
    },
    keys::{Diversifier, FullViewingKey, Scope, SpendingKey},
    note::{RandomSeed, Rho},
    value::NoteValue,
};
use pasta_curves::{
    arithmetic::CurveExt,
    group::{GroupEncoding, ff::PrimeField},
    pallas,
};
use serde_json::{Value, json};

fn frozen_path() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../vault-core/tests/fixtures/governance-common4-components.json")
}

fn oracle() -> Value {
    // Public test-only spending key; no real funds or stored wallet material.
    let sk = SpendingKey::from_bytes([0x42; 32]).into_option().unwrap();
    let fvk = FullViewingKey::from(&sk);
    let ivk_bytes = fvk.to_ivk(Scope::External).to_bytes();
    let ivk = pallas::Scalar::from_repr(ivk_bytes[32..].try_into().unwrap())
        .into_option()
        .unwrap();
    let mut cases = Vec::new();
    for (index, label) in [
        "padding",
        "rseed",
        "rho",
        "gd",
        "pk",
        "value",
        "psi",
        "address_external",
        "address_internal",
    ]
    .into_iter()
    .enumerate()
    {
        let scope = if index == 8 {
            Scope::Internal
        } else {
            Scope::External
        };
        let receiver = fvk.address(Diversifier::from_bytes([7; 11]), scope);
        let receiver_gd = NonIdentityPallasPoint::diversified_base(&receiver);
        let receiver_pk = NonIdentityPallasPoint::transmission_key(&receiver);
        let mut gd = pallas::Point::hash_to_curve("shielded-vote/padding-v1")(&1u32.to_le_bytes());
        let mut pk = gd * ivk;
        if index == 3 {
            gd = pallas::Point::hash_to_curve("shielded-vote/padding-v1")(&2u32.to_le_bytes());
        }
        if index == 4 {
            pk = pallas::Point::hash_to_curve("shielded-vote/padding-v1")(&3u32.to_le_bytes());
        }
        let (gd, pk) = if index >= 7 {
            (receiver_gd, receiver_pk)
        } else {
            (
                NonIdentityPallasPoint::from_bytes(&gd.to_bytes())
                    .into_option()
                    .unwrap(),
                NonIdentityPallasPoint::from_bytes(&pk.to_bytes())
                    .into_option()
                    .unwrap(),
            )
        };
        let rho =
            Rho::from_bytes(&pallas::Base::from(if index == 2 { 19u64 } else { 17u64 }).to_repr())
                .into_option()
                .unwrap();
        let rseed = RandomSeed::from_bytes([if index == 1 { 34 } else { 33 }; 32], &rho)
            .into_option()
            .unwrap();
        let psi = NotePsi::derive(&rseed, &rho);
        let rcm_psi = if index == 6 {
            NotePsi::from_bytes(pallas::Base::from(103u64).to_repr())
                .into_option()
                .unwrap()
        } else {
            psi
        };
        let value = if index == 5 { 123_456_789 } else { 0 };
        let rcm = NoteCommitTrapdoor::derive_v3(
            &rseed,
            &rho,
            &gd,
            &pk,
            NoteValue::from_raw(value),
            &rcm_psi,
        );
        cases.push(json!({
            "case": label,
            "fvk": hex::encode(fvk.to_bytes()),
            "receiver": hex::encode(receiver.to_raw_address_bytes()),
            "rho": hex::encode(rho.to_bytes()),
            "rseed": hex::encode(rseed.as_bytes()),
            "gd": hex::encode(gd.to_bytes()),
            "pk": hex::encode(pk.to_bytes()),
            "value": value,
            "rcm_psi": hex::encode(rcm_psi.to_bytes()),
            "expected": {
                "receiver_gd": hex::encode(receiver_gd.to_bytes()),
                "receiver_pk": hex::encode(receiver_pk.to_bytes()),
                "nk": hex::encode(NullifierDerivingKey::from(&fvk).to_bytes()),
                "psi": hex::encode(psi.to_bytes()),
                "rcm_v3": hex::encode(rcm.to_bytes()),
            },
        }));
    }
    json!({
        "schema": "vizor.governance-component-oracle.v1",
        "synthetic_only": true,
        "component_only_not_a_signing_request": true,
        "owner": "zakura-orchard 4.0.0 circuit::composition::witness",
        "owner_archive_sha256": "ded68d0841754e5cd9c6a976e3c1bf64275fbfa4cfca0e5b4ee5ee44d5bb7e74",
        "cases": cases,
    })
}

#[test]
fn upstream_components_match_frozen_public_oracle() {
    let expected: Value = serde_json::from_slice(&fs::read(frozen_path()).unwrap()).unwrap();
    assert_eq!(oracle(), expected);
}

#[test]
#[ignore = "explicit one-time public oracle capture; never overwrite the frozen vectors"]
fn export_component_oracle() {
    let destination = std::env::var("VAULT_COMPONENT_ORACLE_OUTPUT").unwrap();
    let mut file = fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(destination)
        .unwrap();
    file.write_all(&serde_json::to_vec_pretty(&oracle()).unwrap())
        .unwrap();
    file.write_all(b"\n").unwrap();
}
