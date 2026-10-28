use minicbor::Encoder;
use vault_protocol::{
    AccountCommitment, Error, Message, NetworkId, RequestId, SigningRequest, UrMessageType,
};

fn request() -> SigningRequest {
    SigningRequest::new(
        RequestId([0x11; 32]),
        NetworkId::Testnet,
        AccountCommitment([0x22; 32]),
        vec![0x33; 48],
    )
    .unwrap()
}

fn encode_request_with_information(
    request: &SigningRequest,
    information: impl FnOnce(&mut Encoder<Vec<u8>>),
) -> Vec<u8> {
    let mut encoder = Encoder::new(Vec::new());
    encoder
        .map(7)
        .unwrap()
        .u8(1)
        .unwrap()
        .u8(1)
        .unwrap()
        .u8(2)
        .unwrap()
        .bytes(request.request_id.as_bytes())
        .unwrap()
        .u8(3)
        .unwrap()
        .u8(request.network as u8)
        .unwrap()
        .u8(4)
        .unwrap()
        .bytes(request.account_commitment.as_bytes())
        .unwrap()
        .u8(5)
        .unwrap()
        .bytes(request.pczt())
        .unwrap()
        .u8(6)
        .unwrap()
        .bytes(request.request_digest.as_bytes())
        .unwrap()
        .u8(20)
        .unwrap();
    information(&mut encoder);
    encoder.into_writer()
}

fn decode(bytes: &[u8]) -> Result<Message, Error> {
    Message::decode_for_ur_type(UrMessageType::SignRequest.as_str(), bytes)
}

#[test]
fn information_is_validated_but_is_not_reencoded_or_semantically_bound() {
    let request = request();
    let canonical = Message::SigningRequest(request.clone()).encode().unwrap();
    let with_information = encode_request_with_information(&request, |encoder| {
        encoder
            .map(2)
            .unwrap()
            .u8(1)
            .unwrap()
            .str("display only")
            .unwrap()
            .u8(2)
            .unwrap()
            .array(2)
            .unwrap()
            .u8(7)
            .unwrap()
            .bool(true)
            .unwrap();
    });

    let decoded = decode(&with_information).unwrap();
    assert_eq!(decoded, Message::SigningRequest(request));
    assert_eq!(decoded.encode().unwrap(), canonical);
    assert_ne!(with_information, canonical);
}

#[test]
fn information_values_have_independent_size_and_depth_bounds() {
    let request = request();
    let oversized = encode_request_with_information(&request, |encoder| {
        encoder.str(&"x".repeat(1025)).unwrap();
    });
    assert_eq!(decode(&oversized), Err(Error::ResourceLimit));

    let too_deep = encode_request_with_information(&request, |encoder| {
        for _ in 0..8 {
            encoder.array(1).unwrap();
        }
        encoder.u8(0).unwrap();
    });
    assert_eq!(decode(&too_deep), Err(Error::ResourceLimit));
}

#[test]
fn protocol_map_count_and_shape_are_bounded_before_field_decoding() {
    assert_eq!(decode(&[0xb8, 65]), Err(Error::ResourceLimit));
    assert_eq!(decode(&[0xbf, 0xff]), Err(Error::IndefiniteCbor));
    assert_eq!(decode(&[0x80]), Err(Error::CborShape));

    let mut reserved = Message::SigningRequest(request()).encode().unwrap();
    reserved[0] = 0xa7;
    reserved.extend_from_slice(&[0x07, 0x00]);
    assert_eq!(decode(&reserved), Err(Error::CborShape));
}

#[test]
fn protocol_keys_must_be_minimal_strictly_increasing_and_unique() {
    let duplicate = [0xa2, 0x01, 0x01, 0x01, 0x01];
    assert_eq!(decode(&duplicate), Err(Error::NonCanonicalCbor));

    let descending = [0xa2, 0x02, 0x40, 0x01, 0x01];
    assert_eq!(decode(&descending), Err(Error::NonCanonicalCbor));

    let nonminimal = [0xa1, 0x18, 0x01, 0x01];
    assert_eq!(decode(&nonminimal), Err(Error::NonCanonicalCbor));
}

#[test]
fn information_maps_use_deterministic_key_order() {
    let request = request();
    let descending = encode_request_with_information(&request, |encoder| {
        encoder
            .map(2)
            .unwrap()
            .u8(2)
            .unwrap()
            .u8(0)
            .unwrap()
            .u8(1)
            .unwrap()
            .u8(0)
            .unwrap();
    });
    assert_eq!(decode(&descending), Err(Error::NonCanonicalCbor));
}
