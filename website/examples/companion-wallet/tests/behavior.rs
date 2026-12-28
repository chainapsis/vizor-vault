//! The behavior the guide promises, checked with public synthetic fixtures.

use std::{fs, path::PathBuf, time::Duration};

use companion_wallet::{
    Error, RequestRefusal,
    pairing::{AccountScanner, PairedAccount},
    signing::{self, ResponseScanner, Transaction},
    transport::FrameCycle,
};
use vizor_vault_core::{
    MAX_PCZT_BYTES, SupportedConsensusBranch,
    address_check::{AddressVerdict, verify_address},
    signing_round_verification::{SigningRoundLimits, SigningRoundPrepareError, prepare_request},
    spend::{MissingData, SpendError, SpendPolicy},
};
use vizor_vault_protocol::{
    AccountExport, MAX_SIGNING_TOTAL_PCZT_BYTES, Message, MessageKind, NetworkId, QrFrameEncoder,
    QrReassembler,
    pq_keys::AccountPqKeys,
    signing_limits::RESPONSE_FRAGMENT_BYTES,
    signing_round::{
        SigningRoundRequest, SigningRoundRequestReassembler, SigningRoundRequestReceiveStatus,
        SigningRoundResponse,
    },
};

/// Uses this repository's fixtures, or those of the checkout in VAULT_REPO.
fn fixture(name: &str) -> Vec<u8> {
    let vault = std::env::var_os("VAULT_REPO").map_or_else(
        || PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../.."),
        PathBuf::from,
    );
    fs::read(vault.join("fixtures").join(name)).expect(name)
}

fn round(name: &str) -> Vec<u8> {
    fixture(&format!(
        "native-producer-roundtrip/testnet-ordinary/{name}"
    ))
}

fn export(bytes: &[u8]) -> AccountExport {
    match Message::decode_for_kind(MessageKind::Account, bytes).unwrap() {
        Message::AccountExport(export) => export,
        _ => unreachable!(),
    }
}

fn account() -> PairedAccount {
    PairedAccount::admit(export(&round("account-export.pb")), NetworkId::Testnet).unwrap()
}

fn request() -> SigningRoundRequest {
    SigningRoundRequest::decode(&round("request.pb")).unwrap()
}

#[test]
fn an_account_from_another_network_is_refused() {
    let result = PairedAccount::admit(export(&round("account-export.pb")), NetworkId::Mainnet);
    assert_eq!(result.err(), Some(Error::WrongNetwork));
}

#[test]
fn decoding_does_not_check_the_quantum_safe_signature_but_pairing_does() {
    let unsigned = AccountPqKeys::new(vec![[7; 40]]).unwrap();
    let forged = export(&round("account-export.pb"))
        .with_pq_keys(Some(unsigned.with_binding_signature([1; 64])));
    let bytes = Message::AccountExport(forged).encode().unwrap();
    // The SDK accepts the message.
    let decoded = export(&bytes);
    assert!(decoded.pq_keys.is_some());
    // The wallet must not.
    let result = PairedAccount::admit(decoded, NetworkId::Testnet);
    assert_eq!(result.err(), Some(Error::InvalidQuantumSafeKey));
}

#[test]
fn a_scanner_refuses_other_message_kinds_and_starts_over_after_an_error() {
    let mut scanner = AccountScanner::new(NetworkId::Testnet);
    let mut request_frames = FrameCycle::for_request(&request(), 420).unwrap();
    let wrong = request_frames.next_frame().unwrap();

    let message = Message::AccountExport(export(&round("account-export.pb")));
    let encoder = QrFrameEncoder::for_account_multipart(&message, 300).unwrap();
    let frame = |n| encoder.frame_with_sequence(n).unwrap();
    assert_eq!(encoder.fragment_count(), 2);

    assert!(scanner.receive(&frame(1)).unwrap().is_none());
    assert_eq!(scanner.receive(&wrong).err(), Some(Error::Protocol));
    // The first frame was discarded with the failed session.
    assert!(scanner.receive(&frame(2)).unwrap().is_none());
    assert!(scanner.receive(&frame(1)).unwrap().is_some());
}

#[test]
fn a_timed_session_ends_after_two_minutes_and_an_untimed_one_does_not() {
    let encoder = FrameCycle::for_request(&request(), 420);
    let mut frames = encoder.unwrap();
    let (first, second) = (frames.next_frame().unwrap(), frames.next_frame().unwrap());
    let late = Duration::from_secs(120);

    let mut timed = QrReassembler::new_requests();
    timed.receive(&first, Duration::ZERO).unwrap();
    assert_eq!(
        timed.receive(&second, late),
        Err(vizor_vault_protocol::Error::SessionTimedOut)
    );
    let mut untimed = QrReassembler::new_untimed_requests();
    untimed.receive(&first, Duration::ZERO).unwrap();
    untimed.receive(&second, late).unwrap();
}

#[test]
fn smaller_codes_continue_the_same_scan() {
    let request = request();
    let mut large = FrameCycle::for_request(&request, 420).unwrap();
    let mut camera = SigningRoundRequestReassembler::new_untimed();
    for _ in 0..3 {
        camera
            .receive(&large.next_frame().unwrap(), Duration::ZERO)
            .unwrap();
    }
    let mut small = FrameCycle::for_request(&request, 420)
        .unwrap()
        .with_smaller_codes()
        .unwrap();
    assert_eq!(small.len(), large.len() * 2);
    let completed = (0..small.len()).any(|_| {
        let status = camera.receive(&small.next_frame().unwrap(), Duration::ZERO);
        matches!(
            status.unwrap(),
            SigningRoundRequestReceiveStatus::Complete(received) if *received == request
        )
    });
    assert!(completed);
}

#[test]
fn a_response_verifies_only_for_its_own_request() {
    let account = account();
    let response = SigningRoundResponse::decode(&round("response.pb")).unwrap();
    let prepared = signing::prepare(&account, request()).unwrap();
    signing::verify(prepared, &response).unwrap();

    // The same transaction under new identifiers is a different request.
    let transaction = Transaction {
        request_id: [9; 32],
        compact_pczt: round("compact.pczt"),
    };
    let other = signing::build_request(&account, [8; 32], vec![transaction]).unwrap();
    let prepared = signing::prepare(&account, other).unwrap();
    assert_eq!(
        signing::verify(prepared, &response).err(),
        Some(Error::InvalidResponse)
    );
}

#[test]
fn a_damaged_signature_passes_the_scan_and_fails_verification() {
    let mut bytes = round("response.pb");
    *bytes.last_mut().unwrap() ^= 1;
    let damaged = SigningRoundResponse::decode(&bytes).unwrap();
    let prepared = signing::prepare(&account(), request()).unwrap();

    let mut frames =
        QrFrameEncoder::for_signing_round_response(&damaged, RESPONSE_FRAGMENT_BYTES).unwrap();
    let mut scanner = ResponseScanner::new(&prepared);
    let scanned = scanner
        .receive(&frames.next_frame().unwrap())
        .unwrap()
        .expect("one frame");
    assert_eq!(
        signing::verify(prepared, &scanned).err(),
        Some(Error::InvalidResponse)
    );
}

#[test]
fn signatures_complete_the_original_transaction() {
    let prepared = signing::prepare(&account(), request()).unwrap();
    let sighash = {
        let (_, review) = prepared.member_reviews().next().unwrap();
        review.payment().unwrap().shielded_sighash
    };
    let response = SigningRoundResponse::decode(&round("response.pb")).unwrap();
    let verified = signing::verify(prepared, &response).unwrap();
    let signatures = verified.response().children()[0].signatures();

    let original = round("original.pczt");
    let signed = signing::apply_shielded_signatures(&original, sighash, signatures).unwrap();
    assert_eq!(signed, round("signed.pczt"));
    assert_eq!(
        signing::apply_shielded_signatures(&original, [0; 32], signatures).err(),
        Some(Error::OriginalMismatch)
    );
}

#[test]
fn vault_takes_the_compact_view_and_not_the_original() {
    for (file, accepted) in [("compact.pczt", true), ("original.pczt", false)] {
        let transaction = Transaction {
            request_id: [1; 32],
            compact_pczt: round(file),
        };
        let request = signing::build_request(&account(), [2; 32], vec![transaction]).unwrap();
        assert_eq!(signing::prepare(&account(), request).is_ok(), accepted);
    }
}

#[test]
fn the_original_fixture_lacks_the_signer_memo() {
    let account = account();
    let transaction = Transaction {
        request_id: [1; 32],
        compact_pczt: round("original.pczt"),
    };
    let request = signing::build_request(&account, [2; 32], vec![transaction]).unwrap();
    let policy = SpendPolicy::provisional_exact(
        NetworkId::Testnet,
        SupportedConsensusBranch::from_pczt(&round("original.pczt"), MAX_PCZT_BYTES).unwrap(),
    );
    let limits = SigningRoundLimits::for_signing_request().unwrap();
    assert_eq!(
        prepare_request(account.context(), policy, request, limits).err(),
        Some(SigningRoundPrepareError::InvalidTransaction(
            SpendError::MissingData(MissingData::Memo)
        ))
    );
}

#[test]
fn a_garbage_transaction_is_refused_before_it_is_shown() {
    let transaction = Transaction {
        request_id: [1; 32],
        compact_pczt: vec![0; 64],
    };
    let request = signing::build_request(&account(), [2; 32], vec![transaction]).unwrap();
    assert_eq!(
        signing::prepare(&account(), request).err(),
        Some(Error::Request(RequestRefusal::Unsupported))
    );
}

#[test]
fn the_wallet_can_check_its_own_address_first() {
    let account = account();
    let keys = account.context().account_context();
    let address = keys.orchard_receive_address([0; 11]);
    let check = verify_address(keys, &address, |_| true).unwrap();
    assert_eq!(check.verdict(), AddressVerdict::OwnedReceive);
}

#[test]
fn a_transaction_with_too_many_parts_is_reported_as_too_large() {
    // A version 2 PCZT header that claims 2,000 proprietary fields.
    let mut compact_pczt = b"PCZT\x02\0\0\0".to_vec();
    compact_pczt.extend([5, 1, 1, 0, 0, 1, 0, 0xd0, 0x0f]);
    let transaction = Transaction {
        request_id: [1; 32],
        compact_pczt,
    };
    let request = signing::build_request(&account(), [2; 32], vec![transaction]).unwrap();
    assert_eq!(
        signing::prepare(&account(), request).err(),
        Some(Error::Request(RequestRefusal::TooLarge))
    );
}

#[test]
fn transactions_that_are_too_large_together_are_not_a_scan_problem() {
    let half = MAX_SIGNING_TOTAL_PCZT_BYTES / 2;
    let build = |sizes: [usize; 2]| {
        let transactions = (1..).zip(sizes).map(|(id, size)| Transaction {
            request_id: [id; 32],
            compact_pczt: vec![id; size],
        });
        signing::build_request(&account(), [2; 32], transactions.collect()).err()
    };
    assert_eq!(build([half, MAX_SIGNING_TOTAL_PCZT_BYTES - half]), None);
    assert_eq!(
        build([half, MAX_SIGNING_TOTAL_PCZT_BYTES - half + 1]),
        Some(Error::Request(RequestRefusal::TooLarge))
    );
}
