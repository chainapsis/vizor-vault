use seal_core::governance::{
    GovernanceContext, GovernanceError, MAX_CONTEXT_BYTES, MAX_MONEY, MAX_ROUND_NAME_BYTES,
    PaddingOpening, RealNoteOpening,
};
use serde_json::Value;
use zcash_keys::keys::UnifiedFullViewingKey;
use zcash_protocol::consensus::Network;

const FIXTURES: [&str; 8] = [
    include_str!("fixtures/governance-v3/mainnet-1.json"),
    include_str!("fixtures/governance-v3/mainnet-5.json"),
    include_str!("fixtures/governance-v3/mainnet-6.json"),
    include_str!("fixtures/governance-v3/mainnet-10.json"),
    include_str!("fixtures/governance-v3/testnet-1.json"),
    include_str!("fixtures/governance-v3/testnet-5.json"),
    include_str!("fixtures/governance-v3/testnet-6.json"),
    include_str!("fixtures/governance-v3/testnet-10.json"),
];

fn bytes<const N: usize>(value: &Value) -> [u8; N] {
    let value = value.as_str().unwrap();
    assert_eq!(value.len(), N * 2);
    std::array::from_fn(|i| u8::from_str_radix(&value[i * 2..i * 2 + 2], 16).unwrap())
}

fn context(manifest: &Value, bundle: &Value) -> GovernanceContext {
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

fn first() -> GovernanceContext {
    let m: Value = serde_json::from_str(FIXTURES[0]).unwrap();
    context(&m, &m["bundles"][0])
}

#[test]
fn governance_codec_and_bindings_match_all_pinned_sdk_v3_vectors() {
    let mut bundle_count = 0;
    let mut real_count = 0;
    let mut padding_count = 0;
    for fixture in FIXTURES {
        let m: Value = serde_json::from_str(fixture).unwrap();
        assert_eq!(m["synthetic_only"], true);
        let network = if m["network"] == "mainnet" {
            Network::MainNetwork
        } else {
            Network::TestNetwork
        };
        let ufvk =
            UnifiedFullViewingKey::decode(&network, m["canonical_ufvk"].as_str().unwrap()).unwrap();
        for b in m["bundles"].as_array().unwrap() {
            let context = context(&m, b);
            let encoded = context.encode().unwrap();
            assert!(encoded.len() <= MAX_CONTEXT_BYTES);
            let decoded = GovernanceContext::decode(&encoded).unwrap();
            assert!(decoded == context);
            let facts = decoded
                .derive_bindings(
                    ufvk.orchard().unwrap(),
                    &bytes(&m["hotkey_raw_address_hex"]),
                )
                .unwrap();
            assert_eq!(
                facts.raw_value_zat,
                b["raw_bundle_weight_zatoshi"].as_u64().unwrap()
            );
            assert_eq!(
                facts.delegated_value_zat,
                b["delegated_weight_zatoshi"].as_u64().unwrap()
            );
            let binding = &b["producer_binding"];
            assert_eq!(facts.van, bytes(&binding["van_commitment_hex"]));
            assert_eq!(facts.rho, bytes(&binding["rho_signed_hex"]));
            let real = binding["real_notes"].as_array().unwrap();
            for (i, n) in real.iter().enumerate() {
                assert_eq!(facts.commitments[i], bytes(&n["commitment_hex"]));
                assert_eq!(facts.nullifiers[i], bytes(&n["nullifier_hex"]));
                real_count += 1;
            }
            for (i, n) in binding["padding_openings"]
                .as_array()
                .unwrap()
                .iter()
                .enumerate()
            {
                let slot = real.len() + i;
                assert_eq!(n["slot_index"].as_u64().unwrap() as usize, slot);
                assert_eq!(facts.commitments[slot], bytes(&n["commitment_hex"]));
                assert_eq!(facts.nullifiers[slot], bytes(&n["nullifier_hex"]));
                padding_count += 1;
            }
            bundle_count += 1;
        }
    }
    assert_eq!((bundle_count, real_count, padding_count), (12, 44, 16));
}

#[test]
fn governance_codec_rejects_noncanonical_truncated_and_expanded_encodings() {
    let canonical = first().encode().unwrap();
    for cut in 0..canonical.len() {
        assert!(GovernanceContext::decode(&canonical[..cut]).is_err());
    }
    let mut expanded_array = vec![0x98, 7];
    expanded_array.extend_from_slice(&canonical[1..]);
    assert!(matches!(
        GovernanceContext::decode(&expanded_array),
        Err(GovernanceError::Noncanonical)
    ));
    let mut expanded_version = vec![0x87, 0x18, 1];
    expanded_version.extend_from_slice(&canonical[2..]);
    assert!(matches!(
        GovernanceContext::decode(&expanded_version),
        Err(GovernanceError::Noncanonical)
    ));
    let mut indefinite = canonical.clone();
    indefinite[0] = 0x9f;
    assert!(GovernanceContext::decode(&indefinite).is_err());
    let mut trailing = canonical.clone();
    trailing.push(0);
    assert!(GovernanceContext::decode(&trailing).is_err());
    let mut wrong_version = canonical.clone();
    wrong_version[1] = 2;
    assert!(GovernanceContext::decode(&wrong_version).is_err());
    assert!(matches!(
        GovernanceContext::decode(&vec![0; MAX_CONTEXT_BYTES + 1]),
        Err(GovernanceError::TooLarge)
    ));
    // Tiny inputs must not turn attacker-sized collection hints into allocations.
    for input in [
        vec![0x9b, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff],
        vec![0x87, 1, 0x5a, 0xff, 0xff, 0xff, 0xff],
    ] {
        assert!(GovernanceContext::decode(&input).is_err());
    }
}

#[test]
fn governance_codec_rejects_invalid_layout_values_fields_and_titles() {
    let valid = first();
    for title in [
        "",
        "a\0b",
        "a\nb",
        "a\rb",
        "a\u{000b}b",
        "a\u{000c}b",
        "a\u{0085}b",
        "a\u{2028}b",
        "a\u{2029}b",
        "a\u{061c}b",
        "a\u{200e}b",
        "a\u{202e}b",
        "a\u{2066}b",
        "a\u{2069}b",
    ] {
        let mut c = valid.clone();
        c.round_name = title.into();
        assert!(matches!(c.encode(), Err(GovernanceError::RoundName)));
    }
    let mut c = valid.clone();
    c.round_name = "한".repeat(MAX_ROUND_NAME_BYTES / 3);
    assert!(
        GovernanceContext::decode(&c.encode().unwrap())
            .unwrap()
            .round_name
            == c.round_name
    );
    c.round_name.push('a');
    assert!(c.encode().is_err());
    let mut c = valid.clone();
    c.real_notes.clear();
    assert!(c.encode().is_err());
    let mut c = valid.clone();
    c.padding.pop();
    assert!(c.encode().is_err());
    let mut c = valid.clone();
    c.real_notes[0].scope = 2;
    assert!(c.encode().is_err());
    for value in [0, MAX_MONEY + 1, u64::MAX] {
        let mut c = valid.clone();
        c.real_notes[0].value_zat = value;
        assert!(matches!(c.encode(), Err(GovernanceError::Value)));
    }
    let mut c = valid.clone();
    c.real_notes = vec![c.real_notes[0].clone(); 5];
    c.padding.clear();
    for n in &mut c.real_notes {
        n.value_zat = MAX_MONEY;
    }
    assert!(matches!(c.encode(), Err(GovernanceError::Value)));
    let mut c = valid.clone();
    c.round_id = [0xff; 32];
    assert!(c.encode().is_err());
    let mut c = valid.clone();
    c.van_blinding = [0xff; 32];
    assert!(c.encode().is_err());
    let mut c = valid.clone();
    c.real_notes[0].rho = [0xff; 32];
    assert!(c.encode().is_err());
    let mut c = valid;
    c.padding[0].rho = [0xff; 32];
    assert!(c.encode().is_err());
}

#[test]
fn governance_derivation_rejects_invalid_hotkey_and_sub_ballot_value() {
    let m: Value = serde_json::from_str(FIXTURES[0]).unwrap();
    let key =
        UnifiedFullViewingKey::decode(&Network::MainNetwork, m["canonical_ufvk"].as_str().unwrap())
            .unwrap();
    let mut c = first();
    assert!(
        c.derive_bindings(key.orchard().unwrap(), &[0xff; 43])
            .is_err()
    );
    c.real_notes[0].value_zat = 12_499_999;
    assert!(matches!(
        c.derive_bindings(key.orchard().unwrap(), &bytes(&m["hotkey_raw_address_hex"])),
        Err(GovernanceError::Value)
    ));
}

#[test]
fn governance_metadata_and_opening_mutations_preserve_their_distinct_bindings() {
    let m: Value = serde_json::from_str(FIXTURES[0]).unwrap();
    let key =
        UnifiedFullViewingKey::decode(&Network::MainNetwork, m["canonical_ufvk"].as_str().unwrap())
            .unwrap();
    let hotkey = bytes(&m["hotkey_raw_address_hex"]);
    let original = first();
    let original_bytes = original.encode().unwrap();
    let facts = original
        .derive_bindings(key.orchard().unwrap(), &hotkey)
        .unwrap();
    let mut renamed = original.clone();
    renamed.round_name.push('!');
    let mut later_snapshot = original.clone();
    later_snapshot.snapshot_height += 1;
    for changed in [renamed, later_snapshot] {
        assert_ne!(changed.encode().unwrap(), original_bytes);
        assert!(
            changed
                .derive_bindings(key.orchard().unwrap(), &hotkey)
                .unwrap()
                == facts
        );
    }
    let mut changed = original.clone();
    changed.real_notes[0].value_zat += 1;
    let value_changed = changed
        .derive_bindings(key.orchard().unwrap(), &hotkey)
        .unwrap();
    assert_eq!(value_changed.delegated_value_zat, facts.delegated_value_zat);
    assert_eq!(value_changed.van, facts.van);
    assert_ne!(value_changed.commitments[0], facts.commitments[0]);
    assert_ne!(value_changed.rho, facts.rho);
    changed = original;
    changed.real_notes[0].scope = 1;
    let internal = changed
        .derive_bindings(key.orchard().unwrap(), &hotkey)
        .unwrap();
    assert_ne!(internal.commitments[0], facts.commitments[0]);
    assert_ne!(internal.nullifiers[0], facts.nullifiers[0]);
    assert_ne!(internal.rho, facts.rho);
}
