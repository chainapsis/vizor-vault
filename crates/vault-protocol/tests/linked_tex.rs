use vault_protocol::{
    AccountCommitment, ActionSignature, EffectHash, Error, LinkedTexFundingRequest,
    LinkedTexPaymentRequest, LinkedTexPaymentResponse, LinkedTexRequest, LinkedTexResponse,
    MAX_ACTION_SIGNATURES, Message, NetworkId, PROTOCOL_VERSION, PoolId, RequestId, ReviewHash,
    SigningResponse, TexAccountExtension, TexCapabilities,
};
use zcash_address::{ToAddress, ZcashAddress};
use zcash_protocol::consensus::NetworkType;

fn extension_for_network(network: NetworkId) -> TexAccountExtension {
    let mut pubkey = [0x42; 65];
    pubkey[32] = 2;
    TexAccountExtension::new(
        network,
        0,
        AccountCommitment([0x22; 32]),
        pubkey,
        TexCapabilities::new(TexCapabilities::SIGN_LINKED_TEX).unwrap(),
    )
    .unwrap()
}

fn request() -> LinkedTexRequest {
    request_for_network(NetworkId::Testnet)
}

fn request_for_network(network: NetworkId) -> LinkedTexRequest {
    request_with_tex_network(network, network).unwrap()
}

fn request_with_tex_network(
    network: NetworkId,
    tex_network: NetworkId,
) -> Result<LinkedTexRequest, Error> {
    let extension = extension_for_network(network);
    let funding = LinkedTexFundingRequest::new(
        RequestId([0x31; 32]),
        network,
        extension.ordinary_account_commitment,
        vec![0xa1; 40],
        ReviewHash([0x32; 32]),
        EffectHash([0x33; 32]),
        7,
        {
            let mut key = [0x44; 33];
            key[0] = 2;
            key
        },
        1,
        60_000,
        10_000,
        30_000,
    )
    .unwrap();
    let payment = LinkedTexPaymentRequest::new(
        RequestId([0x41; 32]),
        network,
        extension.ordinary_account_commitment,
        vec![0xb2; 40],
        ReviewHash([0x42; 32]),
        EffectHash([0x43; 32]),
        [0x45; 32],
        1,
        60_000,
        50_000,
        10_000,
    )
    .unwrap();
    LinkedTexRequest::new(
        RequestId([0x51; 32]),
        network,
        extension.ordinary_account_commitment,
        extension.tex_context_commitment,
        2_000_000,
        ZcashAddress::from_tex(
            match tex_network {
                NetworkId::Mainnet => NetworkType::Main,
                NetworkId::Testnet => NetworkType::Test,
            },
            [0x52; 20],
        )
        .encode(),
        [0x52; 20],
        funding,
        payment,
    )
}

fn response(request: &LinkedTexRequest) -> LinkedTexResponse {
    let funding = SigningResponse::new(
        request.funding.request_id,
        request.account_commitment,
        request.funding.request_digest,
        request.funding.review_hash,
        vec![ActionSignature {
            pool: PoolId::Ironwood,
            action_index: 0,
            signature: [0x61; 64],
        }],
    )
    .unwrap();
    let payment =
        LinkedTexPaymentResponse::new(&request.payment, vec![0x30, 6, 2, 1, 1, 2, 1, 1]).unwrap();
    LinkedTexResponse::new(request, funding, payment).unwrap()
}

fn linked_tex_response_with_signature_count(count: u64) -> Vec<u8> {
    let mut encoder = minicbor::Encoder::new(Vec::new());
    encoder
        .array(8)
        .unwrap()
        .u8(PROTOCOL_VERSION)
        .unwrap()
        .u8(8)
        .unwrap()
        .bytes(&[0x11; 32])
        .unwrap()
        .bytes(&[0x22; 32])
        .unwrap()
        .bytes(&[0x33; 32])
        .unwrap()
        .bytes(&[0x44; 32])
        .unwrap()
        .array(5)
        .unwrap()
        .bytes(&[0x55; 32])
        .unwrap()
        .bytes(&[0x66; 32])
        .unwrap()
        .bytes(&[0x77; 32])
        .unwrap()
        .bytes(&[0x88; 32])
        .unwrap()
        .array(count)
        .unwrap();
    encoder.into_writer()
}

#[test]
fn account_extension_and_complete_pair_are_canonical_roundtrips() {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        let extension_message = Message::TexAccountExtension(extension_for_network(network));
        let extension_wire = extension_message.encode().unwrap();
        assert_eq!(extension_wire[2], 6);
        assert_eq!(Message::decode(&extension_wire).unwrap(), extension_message);

        let original = extension_for_network(network);
        assert_eq!(
            TexCapabilities::new(0),
            Err(Error::UnsupportedTexCapabilities(0))
        );
        for raw in [TexCapabilities::SIGN_LINKED_TEX | (1 << 31), 1 << 31] {
            let caps = TexCapabilities::new(raw).unwrap();
            assert_eq!(caps.0, raw);
            assert_eq!(caps.known_bits(), raw & TexCapabilities::KNOWN_MASK);
            assert_eq!(
                caps.supports(TexCapabilities::SIGN_LINKED_TEX),
                raw != 1 << 31
            );
            assert!(!caps.supports(1 << 31));
            let future = TexAccountExtension::new(
                network,
                0,
                original.ordinary_account_commitment,
                original.transparent_account_pubkey,
                caps,
            )
            .unwrap();
            assert_ne!(
                future.tex_context_commitment,
                original.tex_context_commitment
            );
            let wire = Message::TexAccountExtension(future.clone())
                .encode()
                .unwrap();
            assert_eq!(
                Message::decode(&wire),
                Ok(Message::TexAccountExtension(future.clone()))
            );
            let mut tampered = future;
            tampered.capabilities.0 ^= 1 << 30;
            assert_eq!(
                Message::TexAccountExtension(tampered).encode(),
                Err(Error::TexContextCommitmentMismatch)
            );
        }

        let request = request_for_network(network);
        assert_eq!(request.total_recipient_zat, 50_000);
        assert_eq!(request.total_fee_zat, 20_000);
        assert_eq!(request.total_debit_zat, 70_000);
        let request_message = Message::LinkedTexRequest(Box::new(request.clone()));
        let request_wire = request_message.encode().unwrap();
        assert_eq!(request_wire[2], 7);
        assert_eq!(Message::decode(&request_wire).unwrap(), request_message);

        let response_message = Message::LinkedTexResponse(Box::new(response(&request)));
        let response_wire = response_message.encode().unwrap();
        assert_eq!(response_wire[2], 8);
        assert_eq!(Message::decode(&response_wire).unwrap(), response_message);
    }
}

#[test]
fn linked_request_rejects_tex_address_from_the_other_network() {
    assert_eq!(
        request_with_tex_network(NetworkId::Mainnet, NetworkId::Testnet),
        Err(Error::InvalidTexAddress)
    );
    assert_eq!(
        request_with_tex_network(NetworkId::Testnet, NetworkId::Mainnet),
        Err(Error::InvalidTexAddress)
    );
}

#[test]
fn linked_request_rejects_internal_value_double_count_and_wrong_output_link() {
    let mut wrong_value = request();
    wrong_value.payment.input_value_zat += 1;
    assert_eq!(
        Message::LinkedTexRequest(Box::new(wrong_value)).encode(),
        Err(Error::LinkedTexAmountMismatch)
    );

    let mut wrong_output = request();
    wrong_output.payment.parent_output_index += 1;
    assert_eq!(
        Message::LinkedTexRequest(Box::new(wrong_output)).encode(),
        Err(Error::LinkedTexBindingMismatch)
    );
}

#[test]
fn response_rejects_partial_or_foreign_binding() {
    let request = request();
    let mut foreign = response(&request);
    foreign.payment.effect_hash = EffectHash([0xff; 32]);
    assert_eq!(
        LinkedTexResponse::new(&request, foreign.funding, foreign.payment),
        Err(Error::LinkedTexBindingMismatch)
    );

    let mut malformed = Message::LinkedTexResponse(Box::new(response(&request)))
        .encode()
        .unwrap();
    malformed.pop();
    assert!(Message::decode(&malformed).is_err());
}

#[test]
fn response_rejects_unbounded_signature_counts_before_allocation() {
    for (count, expected) in [
        (0, 0),
        (MAX_ACTION_SIGNATURES as u64 + 1, MAX_ACTION_SIGNATURES + 1),
        (u64::MAX, usize::MAX),
    ] {
        assert_eq!(
            Message::decode(&linked_tex_response_with_signature_count(count)),
            Err(Error::ActionSignatureCount(expected)),
        );
    }
}

#[test]
fn existing_ordinary_fixture_remains_byte_identical() {
    let bytes = include_bytes!("../../../fixtures/ordinary-send/account-export.cbor");
    let message = Message::decode(bytes).unwrap();
    assert_eq!(message.encode().unwrap(), bytes);
}
