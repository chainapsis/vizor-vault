//! Raw current-envelope payment reviews shared by the Flutter, Android and iOS
//! parser tests. Each listed producer test writes its review from the live Rust
//! owner, and the manifest is derived from the written files. A stale, missing
//! or unlisted file fails `cargo test -p vizor-vault-mobile`. Regenerate with
//! VAULT_WRITE_ADAPTER_CONTRACTS=1 cargo test --locked -p vizor-vault-mobile --lib round_api::tests

use super::*;
use sha2::{Digest as _, Sha256};
use std::collections::BTreeSet;
use std::path::{Path, PathBuf};

struct Case {
    path: &'static str,
    producer: &'static str,
    origin: &'static str,
}

const CASES: [Case; 10] = [
    Case {
        path: "mixed.json",
        producer: "one_time_mixed_round_projects_sources_and_verifies_the_native_response",
        origin: "Mixed refund, one-time and standard sources",
    },
    Case {
        path: "owned-external.json",
        producer: "mainnet_owned_external_payment_projects_native_review",
        origin: "Orchard input with owned external Ironwood payment",
    },
    Case {
        path: "owned-transparent.json",
        producer: "independent_native_reviews::tex_payment_review_matches_live_owner",
        origin: "Ephemeral transparent input with external TEX recipient",
    },
    Case {
        path: "payments/external-ironwood.json",
        producer: "sapling_payments_project_native_destination_and_debit",
        origin: "Sapling inputs with external Ironwood payment",
    },
    Case {
        path: "payments/owned-transparent.json",
        producer: "sapling_payments_project_native_destination_and_debit",
        origin: "Sapling inputs with owned external transparent output",
    },
    Case {
        path: "payments/transparent-script-hash.json",
        producer: "sapling_payments_project_native_destination_and_debit",
        origin: "Sapling inputs with external transparent script-hash output",
    },
    Case {
        path: "payments/transparent.json",
        producer: "sapling_payments_project_native_destination_and_debit",
        origin: "Sapling inputs with external transparent output",
    },
    Case {
        path: "plain-t-mainnet.json",
        producer: "mainnet_plain_transparent_external_payment_projects_native_review",
        origin: "External-scope transparent input, plain transparent payment and internal Ironwood change",
    },
    Case {
        path: "sapling-consolidation.json",
        producer: "sapling_consolidation_projects_owned_nonzero_outputs",
        origin: "Sapling inputs with owned external Sapling payment",
    },
    Case {
        path: "sapling-self.json",
        producer: "self_only_sapling_round_projects_strict_native_review_before_approval",
        origin: "Sapling inputs with internal Ironwood output",
    },
];

const MANIFEST: &str = "manifest.json";
const REGENERATION: &str = "VAULT_WRITE_ADAPTER_CONTRACTS=1 cargo test --locked -p vizor-vault-mobile --lib round_api::tests";
/// The iOS test names each row's producer; keep its table in step here.
const SWIFT_PRODUCERS: &str = "ios/RunnerTests/SharedSpendTests.swift";

fn root() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/independent-native-reviews")
}

/// Writes or checks one live review, then the manifest derived from all files.
/// Callers hold the process-owner guard, which also serializes these writes.
pub(super) fn check(path: &str, capture: &CapturedRoundReview) {
    assert!(
        CASES.iter().any(|case| case.path == path),
        "unlisted independent native review: {path}"
    );
    let root = root();
    crate::adapter_contracts::check_file(&root.join(path), &capture.review);
    check_manifest(&root);
    super::review_display::check_referenced(path, capture);
}

/// Consumer constants that pin the manifest bytes, by app-relative path and
/// the text that precedes the hex digest. Regeneration rewrites the digest.
const MANIFEST_PINS: [(&str, &str); 3] = [
    (
        "test/support/independent_native_review_fixtures.dart",
        "const _manifestHash =\n    '",
    ),
    (
        "android/app/src/test/kotlin/com/keplr/vizor/vault/IndependentNativeReviews.kt",
        "private const val MANIFEST_SHA256 = \"",
    ),
    ("ios/RunnerTests/SharedSpendTests.swift", "hash(data) == \""),
];

fn check_manifest(root: &Path) {
    let manifest = derived_manifest(root).unwrap_or_else(|error| panic!("{error}"));
    crate::adapter_contracts::check_file(&root.join(MANIFEST), &manifest);
    let digest = hex::encode(Sha256::digest(&manifest));
    let app = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../app");
    for (path, marker) in MANIFEST_PINS {
        let path = app.join(path);
        let source = std::fs::read_to_string(&path).unwrap();
        let pinned = pinned_source(&source, marker, &digest)
            .unwrap_or_else(|error| panic!("{}: {error}", path.display()));
        crate::adapter_contracts::check_file(&path, pinned.as_bytes());
    }
    let swift = std::fs::read_to_string(app.join(SWIFT_PRODUCERS)).unwrap();
    swift_names_producers(&swift).unwrap_or_else(|error| panic!("{SWIFT_PRODUCERS}: {error}"));
}

/// The Swift table must list every case with its exact producer, once, and the
/// regeneration command, so a renamed producer fails here, not only on iOS.
fn swift_names_producers(source: &str) -> Result<(), String> {
    for case in &CASES {
        let row = format!("\"{}\": \"{}\",", case.path, case.producer);
        if source.matches(&row).count() != 1 {
            return Err(format!("expected one producer row {row}"));
        }
    }
    if source.matches(REGENERATION).count() != 1 {
        return Err("expected the regeneration command once".into());
    }
    Ok(())
}

/// Returns the source with its single manifest pin set to `digest`.
fn pinned_source(source: &str, marker: &str, digest: &str) -> Result<String, String> {
    let mut found = source.match_indices(marker);
    let (Some((index, _)), None) = (found.next(), found.next()) else {
        return Err("expected exactly one manifest pin".into());
    };
    let start = index + marker.len();
    let current = source
        .get(start..start + 64)
        .filter(|value| {
            value
                .bytes()
                .all(|byte| matches!(byte, b'0'..=b'9' | b'a'..=b'f'))
        })
        .ok_or("manifest pin is not a lowercase SHA-256 digest")?;
    Ok(format!(
        "{}{digest}{}",
        &source[..start],
        &source[start + current.len()..]
    ))
}

fn inventory(root: &Path) -> Result<BTreeSet<String>, String> {
    fn walk(root: &Path, directory: &Path, found: &mut BTreeSet<String>) -> Result<(), String> {
        let entries = std::fs::read_dir(directory).map_err(|error| error.to_string())?;
        for entry in entries {
            let entry = entry.map_err(|error| error.to_string())?;
            let path = entry.path();
            let kind = entry.file_type().map_err(|error| error.to_string())?;
            let relative = path
                .strip_prefix(root)
                .map_err(|error| error.to_string())?
                .to_str()
                .ok_or("non-UTF-8 independent native review path")?
                .replace('\\', "/");
            if kind.is_dir() {
                walk(root, &path, found)?;
            } else if kind.is_file() {
                found.insert(relative);
            } else {
                return Err(format!(
                    "unexpected independent native review entry: {relative}"
                ));
            }
        }
        Ok(())
    }
    let mut found = BTreeSet::new();
    walk(root, root, &mut found)?;
    Ok(found)
}

/// Derives the manifest from the files on disk and rejects any file that no
/// producer writes, so a hand-added snapshot cannot join the shared corpus.
fn derived_manifest(root: &Path) -> Result<Vec<u8>, String> {
    use serde_json::json;
    let listed: BTreeSet<String> = CASES
        .iter()
        .map(|case| case.path.to_owned())
        .chain([MANIFEST.to_owned()])
        .collect();
    let mut found = inventory(root)?;
    // The manifest is itself an output; its absence only matters to check_file.
    found.insert(MANIFEST.to_owned());
    if found != listed {
        return Err(format!(
            "independent native review inventory differs from its producers: unlisted {:?}, missing {:?}",
            found.difference(&listed).collect::<Vec<_>>(),
            listed.difference(&found).collect::<Vec<_>>(),
        ));
    }
    let mut rows = Vec::new();
    for case in &CASES {
        let bytes = std::fs::read(root.join(case.path)).map_err(|error| error.to_string())?;
        let review: serde_json::Value =
            serde_json::from_slice(&bytes).map_err(|error| format!("{}: {error}", case.path))?;
        rows.push(json!({
            "path": case.path,
            "network": review["network"],
            "schema_version": review["schema_version"],
            "profile": review["profile"],
            "purpose": review["purpose"],
            "bytes": bytes.len(),
            "sha256": hex::encode(Sha256::digest(&bytes)),
            "request_digest": review["request_digest"],
            "review_binding": review["review_binding"],
            "origin": case.origin,
            "producer": format!("vizor_vault_mobile::round_api::tests::{}", case.producer),
        }));
    }
    let mut manifest = json!({
        "synthetic_only": true,
        "scope": "Parser and UI test inputs only. These native payment reviews do not establish consumer acceptance, device behavior, native replay or funding verification.",
        "identity": "Use the full relative path, network and independent request digest. Child IDs and basenames can repeat.",
        "origin": "Generated by the listed vizor-vault-mobile producer tests from retained public synthetic requests and the live Rust review owner. The Mainnet TEX payment reviews a retained payment PCZT; its funding request is not an input.",
        "regeneration": REGENERATION,
        "reviews": rows,
    });
    manifest.sort_all_objects();
    Ok(serde_json::to_vec_pretty(&manifest).unwrap())
}

/// The retained payment PCZT is the child of a generated linked TEX pair. Its
/// builder randomizes the funding transaction, so the PCZT is kept as input
/// and only the review is regenerated.
#[test]
fn tex_payment_review_matches_live_owner() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    assert_eq!(crate::selected_network(), NetworkId::Mainnet);
    let child = SigningRequest::new(
        RequestId::new([0x92; 32]),
        NetworkId::Mainnet,
        selection.account_commitment,
        include_bytes!(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../fixtures/independent-native-review-inputs/owned-transparent-mainnet.payment.pczt"
        ))
        .to_vec(),
    )
    .unwrap();
    let request = final_one_child_round(child);
    let begun = prepare_request(
        request.clone(),
        SpendPolicy::provisional(NetworkId::Mainnet),
        limits(),
    )
    .unwrap();
    let snapshot = review(begun.review()).unwrap();
    assert!(snapshot.verified_intermediates().is_empty());
    let capture = capture_live_payment(&request, &snapshot);
    let member = capture.single_payment("mainnet", 75_000, 10_000, 85_000);
    let [input] = member["transparent_inputs"].as_array().unwrap().as_slice() else {
        panic!("expected one ephemeral input")
    };
    assert_eq!(input["value_zat"], 85_000);
    assert_eq!(input["scope"], "ephemeral");
    assert_eq!(input["sighash_type"], 1);
    assert_eq!(member["outputs"].as_array().unwrap().len(), 1);
    assert_output(member, "transparent", "external_payment", 75_000);
    assert_eq!(member["outputs"][0]["address_kind"], "tex");
    drop(snapshot);
    terminal_cancel(begun.terminal_cancel()).unwrap();
    check("owned-transparent.json", &capture);
}

#[test]
fn manifest_matches_the_generated_reviews() {
    let _guard = crate::lock_process_owner_for_test();
    check_manifest(&root());
}

fn copy_tree(from: &Path, to: &Path) {
    std::fs::create_dir_all(to).unwrap();
    for entry in std::fs::read_dir(from).unwrap() {
        let entry = entry.unwrap();
        let target = to.join(entry.file_name());
        if entry.file_type().unwrap().is_dir() {
            copy_tree(&entry.path(), &target);
        } else {
            std::fs::copy(entry.path(), target).unwrap();
        }
    }
}

#[test]
fn manifest_rejects_a_mutated_missing_or_unlisted_review() {
    let _guard = crate::lock_process_owner_for_test();
    let scratch = std::env::temp_dir().join(format!(
        "vault-independent-native-reviews-{}-{}",
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos()
    ));
    copy_tree(&root(), &scratch);
    let baseline = derived_manifest(&scratch).unwrap();
    assert!(baseline == derived_manifest(&root()).unwrap());
    for case in &CASES {
        let path = scratch.join(case.path);
        let original = std::fs::read(&path).unwrap();
        // A one-byte edit that keeps valid JSON still changes the pinned row.
        let mut mutated = original.clone();
        mutated.push(b'\n');
        std::fs::write(&path, &mutated).unwrap();
        assert!(
            derived_manifest(&scratch).unwrap() != baseline,
            "{} accepted a mutated review",
            case.path
        );
        std::fs::remove_file(&path).unwrap();
        assert!(derived_manifest(&scratch).is_err(), "{} missing", case.path);
        std::fs::write(&path, &original).unwrap();
    }
    for extra in ["unlisted.json", "payments/unlisted.json"] {
        std::fs::write(scratch.join(extra), b"{}").unwrap();
        assert!(derived_manifest(&scratch).is_err(), "{extra} was accepted");
        std::fs::remove_file(scratch.join(extra)).unwrap();
    }
    assert!(derived_manifest(&scratch).unwrap() == baseline);
    std::fs::remove_dir_all(&scratch).unwrap();
}

#[test]
fn manifest_pins_reject_a_stale_missing_or_repeated_consumer_digest() {
    let stale = "a".repeat(64);
    let live = "b".repeat(64);
    for (_, marker) in MANIFEST_PINS {
        let source = format!("before\n{marker}{stale}\nafter\n");
        let pinned = pinned_source(&source, marker, &live).unwrap();
        assert_ne!(pinned, source, "{marker} kept a stale digest");
        assert_eq!(pinned, format!("before\n{marker}{live}\nafter\n"));
        assert_eq!(pinned_source(&pinned, marker, &live).unwrap(), pinned);
        assert!(pinned_source("before\n", marker, &live).is_err());
        assert!(pinned_source(&format!("{source}{source}"), marker, &live).is_err());
        let short = format!("{marker}{}", &stale[..63]);
        assert!(pinned_source(&short, marker, &live).is_err());
        let upper = format!("{marker}{}", "A".repeat(64));
        assert!(pinned_source(&upper, marker, &live).is_err());
    }
}

#[test]
fn swift_producer_table_rejects_a_renamed_or_missing_producer() {
    let swift = std::fs::read_to_string(
        Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../app")
            .join(SWIFT_PRODUCERS),
    )
    .unwrap();
    swift_names_producers(&swift).unwrap();
    for case in &CASES {
        let row = format!("\"{}\": \"{}\",", case.path, case.producer);
        let renamed = swift.replacen(&row, &row.replace(case.producer, "renamed_producer"), 1);
        assert!(swift_names_producers(&renamed).is_err(), "{}", case.path);
        assert!(swift_names_producers(&swift.replacen(&row, "", 1)).is_err());
    }
    assert!(swift_names_producers(&swift.replacen(REGENERATION, "", 1)).is_err());
}
