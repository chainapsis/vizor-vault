use serde_json::Value;
use vizor_vault_core::governance::{
    GovernanceContext, GovernanceError, MAX_CONTEXT_BYTES, MAX_MONEY, MAX_ROUND_NAME_BYTES,
    PaddingOpening, RealNoteOpening,
};
use zcash_keys::keys::UnifiedFullViewingKey;
use zcash_protocol::consensus::Network;

const FIXTURES: [&str; 8] = [
    include_str!("../../../fixtures/governance-v3/mainnet-1.json"),
    include_str!("../../../fixtures/governance-v3/mainnet-5.json"),
    include_str!("../../../fixtures/governance-v3/mainnet-6.json"),
    include_str!("../../../fixtures/governance-v3/mainnet-10.json"),
    include_str!("../../../fixtures/governance-v3/testnet-1.json"),
    include_str!("../../../fixtures/governance-v3/testnet-5.json"),
    include_str!("../../../fixtures/governance-v3/testnet-6.json"),
    include_str!("../../../fixtures/governance-v3/testnet-10.json"),
];

#[path = "../../test-support/governance/governance.rs"]
mod support;
use support::{bytes, context};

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
    assert_eq!(&canonical[..2], &[0x0a, 32]);
    for prefix in [
        &[0x8a, 0, 32][..], // overlong field tag
        &[0x0a, 0xa0, 0],   // overlong field length
        &[0x08, 32],        // incorrect wire type
        &[0x12, 32],        // wrong field order
    ] {
        let mutated = [prefix, &canonical[2..]].concat();
        assert!(GovernanceContext::decode(&mutated).is_err());
    }
    let duplicate = [&canonical[..34], canonical.as_slice()].concat();
    assert!(GovernanceContext::decode(&duplicate).is_err());
    let trailing = [canonical.as_slice(), &[0x38, 0]].concat();
    assert!(GovernanceContext::decode(&trailing).is_err());
    assert!(matches!(
        GovernanceContext::decode(&vec![0; MAX_CONTEXT_BYTES + 1]),
        Err(GovernanceError::TooLarge)
    ));
    // Tiny inputs must not turn attacker-sized collection hints into allocations.
    for input in [
        vec![0x0a, 0xff, 0xff, 0xff, 0xff, 0x0f],
        vec![0x0a, 0x80, 0x80, 0x80, 0x80, 0x10],
    ] {
        assert!(GovernanceContext::decode(&input).is_err());
    }
}

#[test]
fn governance_nested_messages_require_exact_field_presence_and_no_trailing_data() {
    let mut sample = first();
    sample.snapshot_height = 0;
    sample.real_notes[0].scope = 0;
    let canonical = sample.encode().unwrap();
    let mut reader = vizor_vault_protocol::protobuf::Reader::new(&canonical);
    assert_eq!(reader.bytes(1).unwrap(), sample.round_id);
    assert_eq!(reader.string(2).unwrap(), sample.round_name);
    assert_eq!(reader.uint(3).unwrap(), 0);
    let opening = reader.bytes(4).unwrap();
    assert_eq!(&opening[..2], &[0x08, 0]);
    // Nested openings are shorter than 128 bytes. Corrupt the original
    // message while preserving an exact, minimal length for the submessage.
    let start = opening.as_ptr() as usize - canonical.as_ptr() as usize;
    assert_eq!(canonical[start - 1] as usize, opening.len());
    for replacement in [
        opening[2..].to_vec(),
        [&[0x08, 0][..], opening].concat(),
        [&[0x08, 0x80, 0][..], &opening[2..]].concat(),
        [opening, &[0x30, 1]].concat(),
    ] {
        let mut malformed = canonical.clone();
        malformed[start - 1] = u8::try_from(replacement.len()).unwrap();
        malformed.splice(start..start + opening.len(), replacement);
        assert!(GovernanceContext::decode(&malformed).is_err());
    }
}

#[test]
fn governance_codec_rejects_invalid_layout_values_fields_and_titles() {
    let valid = first();
    for title in [
        "a\u{1}b",
        "a\u{ad}b",
        "a\u{200b}b",
        "a\u{200c}b",
        "a\u{200d}b",
        "a\u{2060}b",
        "a\u{feff}b",
        "e\u{301}",
        "a\u{e000}b",
        "a\u{ffff}b",
        "a\u{fe0f}b",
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
