use std::{fs, path::Path, time::Duration};
use vault_protocol::{
    AccountExport, Error, MIN_WALLET_START_HEIGHT, Message, NetworkId, ReceiveStatus, RequestId,
    SeedFingerprint, SigningRequest, UrFragmentEncoder, UrMessageType, UrReassembler,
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

fn append_information(mut body: Vec<u8>, value: &[u8]) -> Vec<u8> {
    assert!((0xa0..0xb7).contains(&body[0]));
    body[0] += 1;
    body.push(22);
    body.extend_from_slice(value);
    body
}

fn unsigned(value: u64) -> Vec<u8> {
    let mut encoder = minicbor::Encoder::new(Vec::new());
    encoder.u64(value).unwrap();
    encoder.into_writer()
}

fn decode(bytes: &[u8]) -> Result<Message, vault_protocol::Error> {
    Message::decode_for_ur_type(UrMessageType::Account.as_str(), bytes)
}

fn fixture(name: &str) -> Vec<u8> {
    let path = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures/account_wallet_start")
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
fn wallet_start_height_survives_canonical_reencoding() {
    for named in [false, true] {
        for height in [419_200, 419_201, 3_529_200, u32::MAX] {
            let body = append_information(
                account_body(NetworkId::Mainnet, named),
                &unsigned(height.into()),
            );
            let decoded = decode(&body).unwrap();
            assert_eq!(
                decoded.encode().unwrap(),
                body,
                "height {height}, named {named}"
            );
        }
    }
}

#[test]
fn wallet_start_height_rejects_zero_pre_sapling_and_overflow() {
    for height in [0, 1, 419_199, u64::from(u32::MAX) + 1] {
        let body = append_information(account_body(NetworkId::Mainnet, false), &unsigned(height));
        assert!(decode(&body).is_err(), "accepted invalid height {height}");
    }
}

#[test]
fn wallet_start_height_rejects_other_cbor_types() {
    for value in [
        vec![0xf6],       // null
        vec![0xf5],       // boolean
        vec![0x20],       // negative integer
        vec![0x61, b'1'], // text
        vec![0x41, 1],    // bytes
        vec![0x80],       // array
        vec![0xa0],       // map
        vec![0xf9, 0, 0], // float
    ] {
        let body = append_information(account_body(NetworkId::Mainnet, false), &value);
        assert!(decode(&body).is_err(), "accepted non-uint value {value:?}");
    }
}

#[test]
fn wallet_start_height_is_not_a_testnet_information_field() {
    let body = append_information(account_body(NetworkId::Testnet, false), &unsigned(419_200));
    assert!(decode(&body).is_err());
}

#[test]
fn absent_height_keeps_the_exact_pre_key_22_encoding_on_both_networks() {
    for (network, named, vector) in [
        (NetworkId::Mainnet, false, "mainnet-no-height"),
        (NetworkId::Mainnet, true, "mainnet-named-no-height"),
        (NetworkId::Testnet, false, "testnet-no-height"),
    ] {
        let original = fixture(vector);
        assert_eq!(account_body(network, named), original);
        let Message::AccountExport(account) = decode(&original).unwrap() else {
            panic!("fixture is not an account")
        };
        assert_eq!(account.wallet_start_height, None);
        assert_eq!(
            Message::AccountExport(account.with_wallet_start_height(None).unwrap())
                .encode()
                .unwrap(),
            original
        );
    }
}

#[test]
fn known_wallet_start_vectors_roundtrip_in_one_account_qr() {
    assert_eq!(MIN_WALLET_START_HEIGHT, 419_200);
    for (name, height) in [
        ("mainnet-minimum", 419_200),
        ("mainnet-maximum", u32::MAX),
        ("mainnet-named-height", 3_529_200),
    ] {
        let original = fixture(name);
        let Message::AccountExport(account) = decode(&original).unwrap() else {
            panic!("fixture is not an account")
        };
        assert_eq!(account.wallet_start_height, Some(height));
        let message = Message::AccountExport(account);
        assert_eq!(message.encode().unwrap(), original);
        let mut encoder = UrFragmentEncoder::new(&message, 32).unwrap();
        assert_eq!(encoder.fragment_count(), 1);
        let frame = encoder.next_fragment().unwrap();
        let mut receiver = UrReassembler::new_for(UrMessageType::Account);
        let ReceiveStatus::Complete(decoded) = receiver.receive(&frame, Duration::ZERO).unwrap()
        else {
            panic!("account fixture did not complete in one QR")
        };
        assert_eq!(decoded.encode().unwrap(), original);
    }
}

#[test]
fn wallet_start_is_outside_account_identity_and_request_hash() {
    let original = fixture("mainnet-named-no-height");
    let Message::AccountExport(base) = decode(&original).unwrap() else {
        panic!("fixture is not an account")
    };
    let hinted = base
        .clone()
        .with_wallet_start_height(Some(3_529_200))
        .unwrap();
    assert_eq!(
        hinted, base,
        "information must not change account semantic equality"
    );
    assert_eq!(hinted.account_commitment, base.account_commitment);
    assert_eq!(hinted.canonical_ufvk, base.canonical_ufvk);
    assert_eq!(hinted.seed_fingerprint, base.seed_fingerprint);
    assert_eq!(hinted.display_name, base.display_name);
    let request_hash = |account: &AccountExport| {
        SigningRequest::new(
            RequestId([0x35; 32]),
            account.network,
            account.account_commitment,
            vec![0x77; 32],
        )
        .unwrap()
        .request_digest
    };
    assert_eq!(request_hash(&hinted), request_hash(&base));
    assert_eq!(
        Message::AccountExport(hinted).encode().unwrap(),
        fixture("mainnet-named-height")
    );
    assert_eq!(Message::AccountExport(base).encode().unwrap(), original);
}

#[test]
fn both_builder_and_encoder_reject_invalid_wallet_start() {
    for (network, height) in [
        (NetworkId::Mainnet, 0),
        (NetworkId::Mainnet, 419_199),
        (NetworkId::Testnet, 419_200),
    ] {
        let Message::AccountExport(mut account) = decode(&account_body(network, false)).unwrap()
        else {
            panic!("fixture is not an account")
        };
        assert_eq!(
            account.clone().with_wallet_start_height(Some(height)),
            Err(Error::CborShape)
        );
        account.wallet_start_height = Some(height);
        assert_eq!(
            Message::AccountExport(account).encode(),
            Err(Error::CborShape)
        );
    }
}

#[test]
fn known_wallet_start_retains_canonical_duplicate_and_trailing_checks() {
    let base = account_body(NetworkId::Mainnet, false);
    let mut nonminimal = vec![0x1b, 0, 0, 0, 0];
    nonminimal.extend_from_slice(&419_200_u32.to_be_bytes());
    assert_eq!(
        decode(&append_information(base.clone(), &nonminimal)),
        Err(Error::NonCanonicalCbor)
    );
    let body = append_information(base, &unsigned(419_200));
    let duplicated = append_information(body.clone(), &unsigned(419_200));
    assert_eq!(decode(&duplicated), Err(Error::NonCanonicalCbor));
    let mut trailing = body;
    trailing.push(0);
    assert_eq!(decode(&trailing), Err(Error::TrailingCbor));
}

#[test]
fn original_account_encoder_preserves_unknown_information_beside_wallet_start() {
    let known = fixture("mainnet-minimum");
    let mut original = known.clone();
    original[0] += 1;
    original.extend_from_slice(&[23, 0x61, b'x']);
    assert_eq!(decode(&original).unwrap().encode().unwrap(), known);
    let mut encoder =
        UrFragmentEncoder::from_encoded_message(UrMessageType::Account, &original, 32).unwrap();
    let (_, exact) = ur::decode(&encoder.next_fragment().unwrap()).unwrap();
    assert_eq!(exact, original);
}
