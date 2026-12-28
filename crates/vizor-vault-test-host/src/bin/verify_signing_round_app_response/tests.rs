use std::fs;
use vizor_vault_test_host::signing_round_verification_fixture::{
    InjectedFailure, generate_to_absent_destination, verify_captured_signing_round_response_at,
};

use vizor_vault_protocol::{QrFrameEncoder, signing_round::SigningRoundResponse};

use super::*;

#[test]
fn pq16_display_cycle_verifies_original_and_rejects_partial_capture() {
    let (request, response, unsigned) = vizor_vault_test_host::pq_wallet::pq16_fixture().unwrap();
    let count = QrFrameEncoder::for_signing_round_request(&request, 200)
        .unwrap()
        .fragment_count();
    assert_eq!((count, unsigned.fee), (18, 795_000));
    let mut encoder = QrFrameEncoder::for_signing_round_response(&response, 882).unwrap();
    let frames = (0..encoder.fragment_count())
        .map(|_| encoder.next_frame().unwrap())
        .collect::<Vec<_>>();
    assert_eq!(frames.len(), 142);
    let check = |frames: &[zeroize::Zeroizing<Vec<u8>>]| {
        verify_frames("pq16", 0, frames, |_, _, _| panic!("ordinary verifier"))
    };
    assert!(check(&frames[..141]).is_err());
    assert_eq!(check(&frames).unwrap().signature_count, 16);
    let mut duplicated = frames;
    duplicated[1] = duplicated[0].clone();
    assert!(check(&duplicated).is_err());
}

#[test]
fn decoded_frames_reassemble_before_original_bound_verification() {
    // Use the same current authority as the app packager. The checked-in
    // corpus predates independent requests and cannot be decoded directly.
    let stage = tempfile::tempdir().unwrap();
    let root = stage.path().join("capture");
    generate_to_absent_destination(&root, InjectedFailure::None).unwrap();
    let verify = |frames: &[zeroize::Zeroizing<Vec<u8>>]| {
        verify_frames("base-ordinary-ironwood", 0, frames, |case, round, bytes| {
            verify_captured_signing_round_response_at(&root, case, round, bytes)
        })
    };
    let bytes =
        fs::read(root.join("testnet/base-ordinary-ironwood/rounds/000-response.pb")).unwrap();
    let response = SigningRoundResponse::decode(&bytes).unwrap();
    let mut encoder = QrFrameEncoder::for_signing_round_response(&response, 400).unwrap();
    let frames = (0..encoder.fragment_count())
        .map(|_| encoder.next_frame().unwrap())
        .collect::<Vec<_>>();
    let receipt = verify(&frames).unwrap();
    assert_eq!(receipt.signature_count, 1);

    let mut duplicate = frames.clone();
    duplicate.insert(1, duplicate[0].clone());
    assert!(verify(&duplicate).is_err());
}

#[test]
fn oversized_input_is_rejected_before_parsing_or_reassembly() {
    let temp = tempfile::tempdir().unwrap();
    let oversized = temp.path().join("frames.json");
    fs::write(&oversized, vec![b' '; MAX_FRAMES_JSON_BYTES + 1]).unwrap();
    assert!(
        read_frames(&oversized)
            .unwrap_err()
            .to_string()
            .contains("too large")
    );

    let too_many = vec![zeroize::Zeroizing::new(vec![8, 1, 16, 5]); ORDINARY_RESPONSE.frames + 1];
    assert!(check_frame_bounds(&too_many).is_err());
    let too_long = vec![zeroize::Zeroizing::new(vec![255; MAX_QR_FRAME_BYTES + 1])];
    assert!(check_frame_bounds(&too_long).is_err());
}
