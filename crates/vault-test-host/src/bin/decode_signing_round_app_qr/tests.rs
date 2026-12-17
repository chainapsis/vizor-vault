use super::*;
use vault_protocol::{
    UrFragmentEncoder,
    signing_round::{SigningRoundRequest, SigningRoundResponse},
};

fn case_fixture(case: &str, name: &str) -> Vec<u8> {
    use vault_test_host::signing_round_verification_fixture::{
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
        "account-export.cbor" => projected.account_export.clone(),
        "rounds/000-request.cbor" => projected.rounds[0].request.clone(),
        "rounds/000-response.cbor" => projected.rounds[0].response.clone(),
        _ => panic!("unsupported public decoder fixture"),
    }
}

fn fixture(name: &str) -> Vec<u8> {
    case_fixture("base-ordinary-ironwood", &format!("rounds/{name}"))
}

fn account_frames(case: &str) -> Vec<String> {
    let message = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::Account.as_str(),
        &case_fixture(case, "account-export.cbor"),
    )
    .unwrap();
    let mut encoder = UrFragmentEncoder::new(&message, 200).unwrap();
    (0..encoder.fragment_count())
        .map(|_| encoder.next_fragment().unwrap())
        .collect()
}

fn request_frames() -> Vec<String> {
    let request = SigningRoundRequest::decode(&fixture("000-request.cbor")).unwrap();
    let mut encoder = UrFragmentEncoder::for_signing_round_request(&request, 200).unwrap();
    (0..encoder.fragment_count())
        .map(|_| encoder.next_fragment().unwrap())
        .collect()
}

fn response_frames() -> Vec<String> {
    let response = SigningRoundResponse::decode(&fixture("000-response.cbor")).unwrap();
    let mut encoder = UrFragmentEncoder::for_signing_round_response(&response, 200).unwrap();
    (0..encoder.fragment_count())
        .map(|_| encoder.next_fragment().unwrap())
        .collect()
}

#[test]
fn actual_accepted_account_request_and_response_round_trip_to_fresh_canonical_outputs() {
    let directory = tempfile::tempdir().unwrap();
    for (kind, frames, expected_name, output_name) in [
        (
            Kind::Request,
            request_frames(),
            "000-request.cbor",
            "request.cbor",
        ),
        (
            Kind::Response,
            response_frames(),
            "000-response.cbor",
            "response.cbor",
        ),
    ] {
        let canonical = decode_primary_cycle(kind, &frames).unwrap();
        assert_eq!(canonical, fixture(expected_name));
        let output = directory.path().join(output_name);
        decode_to_path(kind, &frames, &output).unwrap();
        assert_eq!(fs::read(output).unwrap(), fixture(expected_name));
    }

    for case in [
        "base-ordinary-ironwood",
        "nfkd-hidden-owned-transparent-two-round",
    ] {
        let frames = account_frames(case);
        let expected = case_fixture(case, "account-export.cbor");
        assert_eq!(
            decode_primary_cycle(Kind::Account, &frames).unwrap(),
            expected
        );
        let output = directory.path().join(format!("{case}-account.cbor"));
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
        (Kind::Response, vec!["not-a-ur-frame".to_owned()]),
    ];
    let directory = tempfile::tempdir().unwrap();
    for (index, (kind, frames)) in cases.into_iter().enumerate() {
        let output = directory.path().join(format!("invalid-{index}.cbor"));
        assert!(decode_to_path(kind, &frames, &output).is_err());
        assert!(!output.exists());
    }

    let output = directory.path().join("existing.cbor");
    fs::write(&output, b"sentinel").unwrap();
    let canonical = decode_primary_cycle(Kind::Request, &valid_request).unwrap();
    assert!(write_new(&output, &canonical).is_err());
    assert_eq!(fs::read(output).unwrap(), b"sentinel");

    let malformed = directory.path().join("malformed.json");
    fs::write(&malformed, b"not-json").unwrap();
    assert!(read_frames(Kind::Request, &malformed).is_err());
    let oversized = directory.path().join("oversized.json");
    for kind in [Kind::Account, Kind::Request, Kind::Response] {
        fs::write(&oversized, vec![b' '; kind.max_json_bytes() + 1]).unwrap();
        assert!(read_frames(kind, &oversized).is_err());
    }
}
