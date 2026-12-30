use super::*;
use vizor_vault_protocol::{
    QrFrameEncoder,
    signing_round::{SigningRoundRequest, SigningRoundResponse},
};

fn case_fixture(case: &str, name: &str) -> Vec<u8> {
    use vizor_vault_test_host::signing_round_verification_fixture::{
        CapturedCase, InjectedFailure, generate_to_absent_destination, load_captured_case,
    };

    // Use one verified capture for both sides of randomized round trips.
    // The archived manifest-bearing tree predates independent requests.
    static CASES: std::sync::OnceLock<[CapturedCase; 2]> = std::sync::OnceLock::new();
    const NAMES: [&str; 2] = [
        "base-ordinary-ironwood",
        "nfkd-hidden-owned-transparent-two-round",
    ];
    let cases = CASES.get_or_init(|| {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join("capture");
        generate_to_absent_destination(&root, InjectedFailure::None).unwrap();
        NAMES.map(|name| load_captured_case(&root, name).unwrap())
    });
    let projected = &cases[NAMES.iter().position(|&name| name == case).unwrap()];
    match name {
        "account-export.pb" => projected.account_export.clone(),
        "rounds/000-request.pb" => projected.rounds[0].request.clone(),
        "rounds/000-response.pb" => projected.rounds[0].response.clone(),
        _ => panic!("unsupported public decoder fixture"),
    }
}

fn fixture(name: &str) -> Vec<u8> {
    case_fixture("base-ordinary-ironwood", &format!("rounds/{name}"))
}

fn account_frames(case: &str) -> Vec<zeroize::Zeroizing<Vec<u8>>> {
    let message = Message::decode_for_kind(
        vizor_vault_protocol::MessageKind::Account,
        &case_fixture(case, "account-export.pb"),
    )
    .unwrap();
    let mut encoder = QrFrameEncoder::new(&message, 200).unwrap();
    (0..encoder.fragment_count())
        .map(|_| encoder.next_frame().unwrap())
        .collect()
}

fn request_frames() -> Vec<zeroize::Zeroizing<Vec<u8>>> {
    let request = SigningRoundRequest::decode(&fixture("000-request.pb")).unwrap();
    let mut encoder = QrFrameEncoder::for_signing_round_request(&request, 200).unwrap();
    (0..encoder.fragment_count())
        .map(|_| encoder.next_frame().unwrap())
        .collect()
}

fn response_frames() -> Vec<zeroize::Zeroizing<Vec<u8>>> {
    let response = SigningRoundResponse::decode(&fixture("000-response.pb")).unwrap();
    let mut encoder = QrFrameEncoder::for_signing_round_response(&response, 200).unwrap();
    (0..encoder.fragment_count())
        .map(|_| encoder.next_frame().unwrap())
        .collect()
}

#[test]
fn actual_accepted_account_request_and_response_round_trip_to_fresh_canonical_outputs() {
    let directory = tempfile::tempdir().unwrap();
    for (kind, frames, expected_name, output_name) in [
        (
            Kind::Request,
            request_frames(),
            "000-request.pb",
            "request.pb",
        ),
        (
            Kind::Response,
            response_frames(),
            "000-response.pb",
            "response.pb",
        ),
    ] {
        let canonical = decode_primary_cycle(kind, &frames).unwrap();
        assert_eq!(canonical.as_slice(), fixture(expected_name));
        let output = directory.path().join(output_name);
        decode_to_path(kind, &frames, &output).unwrap();
        assert_eq!(fs::read(output).unwrap(), fixture(expected_name));
    }

    for case in [
        "base-ordinary-ironwood",
        "nfkd-hidden-owned-transparent-two-round",
    ] {
        let frames = account_frames(case);
        let expected = case_fixture(case, "account-export.pb");
        assert_eq!(
            decode_primary_cycle(Kind::Account, &frames)
                .unwrap()
                .as_slice(),
            expected
        );
        let output = directory.path().join(format!("{case}-account.pb"));
        decode_to_path(Kind::Account, &frames, &output).unwrap();
        assert_eq!(fs::read(output).unwrap(), expected);
    }
}

#[test]
fn invalid_cycles_never_publish_and_existing_outputs_are_not_overwritten() {
    let valid_request = request_frames();
    let valid_response = response_frames();
    let valid_account = account_frames("base-ordinary-ironwood");
    let mut duplicate = valid_request.clone();
    duplicate.insert(1, duplicate[0].clone());
    let mut incomplete = valid_request.clone();
    incomplete.pop();
    let mut trailing = valid_request.clone();
    trailing.push(valid_request[0].clone());
    let cases = [
        (Kind::Request, duplicate),
        (Kind::Request, incomplete),
        (Kind::Request, trailing),
        (Kind::Request, valid_response),
        (Kind::Request, valid_account.clone()),
        (Kind::Account, valid_request.clone()),
        (Kind::Response, valid_request.clone()),
        (Kind::Response, vec![zeroize::Zeroizing::new(vec![0xff, 0])]),
    ];
    let directory = tempfile::tempdir().unwrap();
    for (index, (kind, frames)) in cases.into_iter().enumerate() {
        let output = directory.path().join(format!("invalid-{index}.pb"));
        assert!(decode_to_path(kind, &frames, &output).is_err());
        assert!(!output.exists());
    }

    let output = directory.path().join("existing.pb");
    fs::write(&output, b"sentinel").unwrap();
    let canonical = decode_primary_cycle(Kind::Request, &valid_request).unwrap();
    assert!(write_new(&output, &canonical).is_err());
    assert_eq!(fs::read(output).unwrap(), b"sentinel");

    let malformed = directory.path().join("malformed.json");
    fs::write(&malformed, b"not-json").unwrap();
    assert!(read_frames(Kind::Request, &malformed).is_err());
    fs::write(&malformed, br#"["sensitive input"]"#).unwrap();
    let error = read_frames(Kind::Request, &malformed).unwrap_err();
    assert!(!format!("{error:#}").contains("sensitive input"));
    let oversized = directory.path().join("oversized.json");
    for kind in [Kind::Account, Kind::Request, Kind::Response] {
        fs::write(&oversized, vec![b' '; kind.max_json_bytes() + 1]).unwrap();
        assert!(read_frames(kind, &oversized).is_err());
    }
}
