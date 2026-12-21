use std::collections::BTreeMap;

use super::*;

#[test]
fn generated_fixture_pins_exact_boundaries_and_economic_review() {
    let root = tempfile::tempdir().unwrap();
    let destination = root.path().join("fixture");
    write_fixtures(&destination).unwrap();

    let manifest: Value =
        serde_json::from_slice(&fs::read(destination.join("manifest.json")).unwrap()).unwrap();
    let cases = manifest["cases"].as_array().unwrap();
    assert_eq!(
        cases
            .iter()
            .map(|case| case["id"].as_str().unwrap())
            .collect::<Vec<_>>(),
        [
            "pczt-at-limit",
            "pczt-over-limit",
            "envelope-at-limit",
            "envelope-over-limit",
        ]
    );
    assert_eq!(cases[0]["pcztBytes"], PCZT_LIMIT);
    assert_eq!(cases[1]["pcztBytes"], PCZT_LIMIT + 1);
    assert_eq!(cases[2]["payloadBytes"], MAX_SIGNING_ENVELOPE_BYTES);
    assert_eq!(cases[3]["payloadBytes"], MAX_SIGNING_ENVELOPE_BYTES + 1);
    assert_eq!(cases[0]["expectedTerminal"], "preflightComplete");
    assert_eq!(cases[1]["expectedTerminal"], "resource_limit");
    assert_eq!(cases[2]["expectedTerminal"], "invalid_input");
    assert_eq!(cases[3]["expectedTerminal"], "resource_limit");
    assert_eq!(
        manifest["recovery"]["sourceRelation"],
        "exact unchanged test-immediate-17 producer request"
    );

    let Message::SigningRoundRequest(round) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::RoundRequest.as_str(),
        &fs::read(destination.join("pczt-at-limit/payload.cbor")).unwrap(),
    )
    .unwrap() else {
        panic!("boundary request is not a sign-request")
    };
    let boundary = round.children()[0].request();
    assert_eq!(boundary.pczt().len(), PCZT_LIMIT);
    assert_eq!(
        fs::read(destination.join("recovery-request/payload.cbor")).unwrap(),
        NativeImmediateCase::TestnetSeventeen.request_bytes()
    );
    assert_ne!(
        fs::read(destination.join("pczt-at-limit/expected-review.json")).unwrap(),
        fs::read(destination.join("recovery-request/expected-review.json")).unwrap()
    );
}

#[test]
fn generation_is_deterministic_and_never_replaces_a_destination() {
    let root = tempfile::tempdir().unwrap();
    let first = root.path().join("first");
    let second = root.path().join("second");
    write_fixtures(&first).unwrap();
    write_fixtures(&second).unwrap();
    let first_snapshot = snapshot(&first);
    assert_eq!(first_snapshot, snapshot(&second));
    assert!(write_fixtures(&first).is_err());
    assert_eq!(first_snapshot, snapshot(&first));
}

#[test]
fn canonical_wrapped_oversized_inputs_reset_before_unchanged_recovery() {
    let source = NativeImmediateCase::TestnetSeventeen;
    let Message::SigningRoundRequest(round) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::RoundRequest.as_str(),
        source.request_bytes(),
    )
    .unwrap() else {
        panic!("Immediate source request is not a sign-request")
    };
    let request = round.children()[0].request();
    let boundary = exact_boundary_pczt(request.pczt()).unwrap();
    let mut oversized = boundary;
    oversized.push(0);
    let oversized_frames = frames_for_raw_envelope(
        &raw_round_request_envelope(request, &oversized),
        BOUNDARY_FRAGMENT_BYTES,
    )
    .unwrap();
    let recovery_frames =
        frames_for_raw_envelope(source.request_bytes(), RECOVERY_FRAGMENT_BYTES).unwrap();
    let mut owner = UrReassembler::new_for(UrMessageType::RoundRequest);
    let mut terminal = None;
    for (index, frame) in oversized_frames.iter().enumerate() {
        match owner.receive(frame, Duration::from_millis(index as u64)) {
            Ok(ReceiveStatus::Incomplete { .. } | ReceiveStatus::Duplicate { .. }) => {}
            other => {
                terminal = Some(other);
                break;
            }
        }
    }
    assert_eq!(
        terminal.unwrap().unwrap_err(),
        Error::PcztTooLarge(PCZT_LIMIT + 1)
    );
    for (index, frame) in recovery_frames.iter().enumerate() {
        let result = owner
            .receive(
                frame,
                Duration::from_millis(oversized_frames.len() as u64 + index as u64 + 1),
            )
            .unwrap();
        if index + 1 == recovery_frames.len() {
            assert!(matches!(
                result,
                ReceiveStatus::Complete(ref message)
                    if message.encode().unwrap() == source.request_bytes()
            ));
        } else {
            assert!(matches!(result, ReceiveStatus::Incomplete { .. }));
        }
    }
}

fn snapshot(root: &Path) -> BTreeMap<std::path::PathBuf, Vec<u8>> {
    let mut pending = vec![root.to_path_buf()];
    let mut files = BTreeMap::new();
    while let Some(directory) = pending.pop() {
        for entry in fs::read_dir(&directory).unwrap() {
            let entry = entry.unwrap();
            if entry.file_type().unwrap().is_dir() {
                pending.push(entry.path());
            } else {
                files.insert(
                    entry.path().strip_prefix(root).unwrap().to_path_buf(),
                    fs::read(entry.path()).unwrap(),
                );
            }
        }
    }
    files
}
