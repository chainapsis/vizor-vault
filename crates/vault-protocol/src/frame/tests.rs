use crate::*;
use signing_round::{
    SigningRoundRequestReassembler as Receiver, SigningRoundRequestReceiveStatus as Status,
    SigningRoundResponseReassembler,
};

const REQUEST: &[u8] = include_bytes!(
    "../../../../fixtures/hash-domains-v1/native-producer-roundtrip/mainnet-ordinary/request.cbor"
);
fn encoder() -> UrFragmentEncoder {
    UrFragmentEncoder::from_encoded_message(UrMessageType::RoundRequest, REQUEST, 420).unwrap()
}

#[test]
fn single_part_piece_data_boundaries() {
    for n in [
        MAX_FRAGMENT_DATA_BYTES - 1,
        MAX_FRAGMENT_DATA_BYTES,
        MAX_FRAGMENT_DATA_BYTES + 1,
    ] {
        let text = qr_frame_text(&vec![0xff; n]).unwrap();
        assert!(qr_frame_bytes(&text).unwrap().iter().all(|b| *b == 0xff));
        let result =
            UrFragmentEncoder::from_encoded_message(UrMessageType::RoundRequest, REQUEST, n);
        assert_eq!(result.is_ok(), n <= MAX_FRAGMENT_DATA_BYTES);
    }
    for piece in [0, 1] {
        assert!(
            UrFragmentEncoder::from_encoded_message(UrMessageType::RoundRequest, REQUEST, piece)
                .is_err()
        );
    }
}

#[test]
fn every_public_reassembler_rejects_oversize_single_part_data() {
    for kind in [
        UrMessageType::Account,
        UrMessageType::RoundRequest,
        UrMessageType::RoundResponse,
    ] {
        let mut frame = vec![
            8, 1, 16, kind as u8, 24, 0x81, 12, 37, 0, 0, 0, 0, 40, 1, 48, 0, 58, 0x81, 12,
        ];
        frame.resize(frame.len() + MAX_FRAGMENT_DATA_BYTES + 1, 0);
        let crc = Crc::<u32>::new(&CRC_32_ISO_HDLC).checksum(&frame);
        frame.push(69);
        frame.extend_from_slice(&crc.to_le_bytes());
        let text = qr_frame_text(&frame).unwrap();
        let now = Duration::ZERO;
        assert!(UrReassembler::new().receive(&text, now).is_err());
        assert!(Receiver::new().receive(&text, now).is_err());
        assert!(
            SigningRoundResponseReassembler::new()
                .receive(&text, now)
                .is_err()
        );
    }
}

#[test]
fn mixed_case_and_non_ascii_boundaries() {
    let text = encoder().next_fragment().unwrap();
    let wire = qr_frame_bytes(&text).unwrap();
    assert!(wire.starts_with(&[8, 1, 16, 4]));
    assert_eq!(
        qr_frame_bytes(&text.to_ascii_uppercase())
            .unwrap()
            .as_slice(),
        wire.as_slice()
    );
    for bad in [
        "ur:vv-round-request/abcd",
        "VQ:zz",
        "VQ:00é",
        "vq:0",
        "VQ:",
        "",
    ] {
        assert!(qr_frame_bytes(bad).is_err());
        assert!(Receiver::new().receive(bad, Duration::ZERO).is_err());
    }
}

#[test]
fn density_changes_keep_progress_and_replace_lost_sources_with_repairs() {
    let now = Duration::ZERO;
    let mut rx = Receiver::new();
    let mut high = encoder();
    let k = high.fragment_count() * 2;
    assert_eq!(high.packing(), 2);
    let first = high.next_fragment().unwrap();
    assert!(
        matches!(rx.receive(&first,now),Ok(Status::Pending{unique_fragments:2,expected_fragments}) if expected_fragments as usize==k)
    );
    let low = high.with_packing(1).unwrap();
    assert!(matches!(
        rx.receive(&low.fragment_with_sequence(2).unwrap(), now),
        Ok(Status::Duplicate {
            unique_fragments: 2,
            ..
        })
    ));
    for i in (k + 1..=2 * k - 2).rev() {
        let frame = low.fragment_with_sequence(i as u32).unwrap();
        let status = rx.receive(&frame, now).unwrap();
        if i == k + 1 {
            let Status::Complete(decoded) = status else {
                panic!("missing repair")
            };
            assert!(decoded.encode_sensitive().unwrap().as_slice() == REQUEST);
        } else {
            assert!(matches!(status, Status::Pending { .. }));
        }
    }
}

fn alter(frame: &str, repair_crc: bool) -> String {
    let mut bytes = qr_frame_bytes(frame).unwrap();
    let end = bytes.len() - 5;
    bytes[end - 1] ^= 1;
    if repair_crc {
        let crc = Crc::<u32>::new(&CRC_32_ISO_HDLC).checksum(&bytes[..end]);
        bytes[end + 1..].copy_from_slice(&crc.to_le_bytes());
    }
    qr_frame_text(&bytes).unwrap()
}

#[test]
fn reject_corruption_conflicts_and_surplus_shards_then_reset() {
    let high = encoder();
    let low = encoder().with_packing(1).unwrap();
    let now = Duration::ZERO;
    let mut rx = Receiver::new();
    let first = high.fragment_with_sequence(1).unwrap();
    assert!(rx.receive(&alter(&first, false), now).is_err());
    rx.receive(&first, now).unwrap();
    assert!(matches!(
        rx.receive(&alter(&first, true), now),
        Err(Error::MixedSession)
    ));
    let k = low.fragment_count() as u32;
    // Leave two sources out but include one repair. The first source in
    // the final pair reaches K. Its companion must still be checked.
    for seq in 3..=k + 1 {
        rx.receive(&low.fragment_with_sequence(seq).unwrap(), now)
            .unwrap();
    }
    assert!(matches!(
        rx.receive(&alter(&first, true), now),
        Err(Error::MixedSession)
    ));
    rx.receive(&alter(&first, true), now).unwrap();
    let n = high.fragment_count() as u32;
    for seq in 2..n {
        rx.receive(&high.fragment_with_sequence(seq).unwrap(), now)
            .unwrap();
    }
    assert!(
        rx.receive(&high.fragment_with_sequence(n).unwrap(), now)
            .is_err()
    );
    rx.receive(&first, now).unwrap();
    assert!(matches!(
        rx.receive(&first, SESSION_TIMEOUT),
        Err(Error::SessionTimedOut)
    ));
}
