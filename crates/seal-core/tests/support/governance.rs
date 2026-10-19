use seal_core::governance::{GovernanceContext, PaddingOpening, RealNoteOpening};
use serde_json::Value;

pub fn bytes<const N: usize>(value: &Value) -> [u8; N] {
    let value = value.as_str().unwrap();
    assert_eq!(value.len(), N * 2);
    std::array::from_fn(|i| u8::from_str_radix(&value[i * 2..i * 2 + 2], 16).unwrap())
}

pub fn context(manifest: &Value, bundle: &Value) -> GovernanceContext {
    let binding = &bundle["producer_binding"];
    GovernanceContext {
        round_id: bytes(&manifest["round_id"]),
        round_name: manifest["round_name"].as_str().unwrap().to_owned(),
        snapshot_height: manifest["snapshot_height"]
            .as_u64()
            .unwrap()
            .try_into()
            .unwrap(),
        real_notes: binding["real_notes"]
            .as_array()
            .unwrap()
            .iter()
            .map(|n| RealNoteOpening {
                scope: n["scope"].as_u64().unwrap().try_into().unwrap(),
                diversifier: bytes(&n["diversifier_hex"]),
                value_zat: n["value_zatoshi"].as_u64().unwrap(),
                rho: bytes(&n["rho_hex"]),
                rseed: bytes(&n["rseed_hex"]),
            })
            .collect(),
        padding: binding["padding_openings"]
            .as_array()
            .unwrap()
            .iter()
            .map(|n| PaddingOpening {
                rho: bytes(&n["rho_hex"]),
                rseed: bytes(&n["rseed_hex"]),
            })
            .collect(),
        van_blinding: bytes(&binding["van_blinding_hex"]),
    }
}
