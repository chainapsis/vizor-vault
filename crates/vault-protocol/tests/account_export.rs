use std::{fs, path::Path, time::Duration};
use vault_protocol::{
    AccountExport, Error, Message, NetworkId, ReceiveStatus, SeedFingerprint, UrFragmentEncoder,
    UrMessageType, UrReassembler,
};

fn account_body(network: NetworkId, named: bool) -> Vec<u8> {
    let account = AccountExport::new(
        network,
        0,
        SeedFingerprint([0x51; 32]),
        "uview1public-wallet-start-fixture".to_owned(),
    )
    .unwrap()
    .with_display_name(named.then(|| "Public fixture".to_owned()))
    .unwrap();
    Message::AccountExport(account).encode().unwrap()
}

fn decode(bytes: &[u8]) -> Result<Message, Error> {
    Message::decode_for_ur_type(UrMessageType::Account.as_str(), bytes)
}

fn fixture(name: &str) -> Vec<u8> {
    let path = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/account-export")
        .join(format!("{name}.hex"));
    let text = fs::read_to_string(path).unwrap();
    let text = text.trim();
    assert_eq!(text.len() % 2, 0);
    (0..text.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(&text[i..i + 2], 16).unwrap())
        .collect()
}

#[test]
fn accounts_encode_exactly_as_recorded() {
    for (network, named, vector) in [
        (NetworkId::Mainnet, false, "mainnet"),
        (NetworkId::Mainnet, true, "mainnet-named"),
        (NetworkId::Testnet, false, "testnet"),
    ] {
        let original = fixture(vector);
        assert_eq!(account_body(network, named), original);
        assert_eq!(decode(&original).unwrap().encode().unwrap(), original);
    }
}

/// Earlier versions sent a wallet-start height as key 22.
#[test]
fn an_account_qr_with_a_start_height_is_the_same_account() {
    let former = fixture("mainnet-named-former-start-height");
    let current = fixture("mainnet-named");
    let frame = ur::encode(&former, UrMessageType::Account.as_str());
    let mut receiver = UrReassembler::new_for(UrMessageType::Account);
    let ReceiveStatus::Complete(Message::AccountExport(account)) =
        receiver.receive(&frame, Duration::ZERO).unwrap()
    else {
        panic!("the fixture is one account QR")
    };
    let Message::AccountExport(expected) = decode(&current).unwrap() else {
        panic!("the fixture is an account")
    };
    assert_eq!(account, expected);
    assert_eq!(account.account_commitment, expected.account_commitment);
    assert_eq!(account.display_name, expected.display_name);
    assert_eq!(Message::AccountExport(account).encode().unwrap(), current);

    // Its key 22, whatever it holds, is now unknown information.
    let mut unusual = current;
    unusual[0] += 1;
    unusual.extend_from_slice(&[22, 0x61, b'x']);
    assert_eq!(decode(&unusual), decode(&former));
    unusual.push(0);
    assert_eq!(decode(&unusual), Err(Error::TrailingCbor));
}

#[test]
fn all_account_densities_carry_the_same_canonical_body() {
    let bytes = fixture("mainnet-named");
    let message = decode(&bytes).unwrap();
    let mut default = UrFragmentEncoder::for_account(&message).unwrap();
    let single = default.next_fragment().unwrap();
    assert_eq!(single, ur::encode(&bytes, UrMessageType::Account.as_str()));

    let collect = |mut encoder: UrFragmentEncoder| {
        (0..encoder.fragment_count())
            .map(|_| encoder.next_fragment().unwrap())
            .collect::<Vec<_>>()
    };
    let half = bytes.len().div_ceil(2);
    let levels = [half, half.div_ceil(2)].map(|piece_size| {
        collect(UrFragmentEncoder::for_account_multipart(&message, piece_size).unwrap())
    });
    assert_eq!(levels[0].len(), 2);
    assert_eq!(levels[1].len(), 4);
    for (level, target) in levels.iter().enumerate() {
        let other = &levels[1 - level];
        for partial in 1..other.len() {
            let mut receiver = UrReassembler::new_for(UrMessageType::Account);
            for frame in &other[..partial] {
                assert!(matches!(
                    receiver.receive(frame, Duration::ZERO).unwrap(),
                    ReceiveStatus::Incomplete { .. }
                ));
            }
            for (index, frame) in target.iter().enumerate() {
                let result = receiver.receive(frame, Duration::ZERO).unwrap();
                if index + 1 == target.len() {
                    let ReceiveStatus::Complete(actual) = result else {
                        panic!("account did not complete")
                    };
                    assert_eq!(actual.encode().unwrap(), bytes);
                } else {
                    assert_eq!(
                        result,
                        ReceiveStatus::Incomplete {
                            unique_fragments: index + 1,
                            expected_fragments: target.len() as u32,
                        }
                    );
                }
            }
        }
        let mut receiver = UrReassembler::new_for(UrMessageType::Account);
        receiver.receive(&target[0], Duration::ZERO).unwrap();
        let ReceiveStatus::Complete(completed) = receiver.receive(&single, Duration::ZERO).unwrap()
        else {
            panic!("single-frame account must complete");
        };
        assert_eq!(completed, message);
    }
}
