//! Public keys and the address for a wallet to receive at: what they are, what they
//! can do, and every refusal.

use vault_pq::{
    PqAccount, PqError, account_keys, derive_keys, receive_address, review, review_keys, sign,
};
use vault_protocol::{
    AccountCommitment, NetworkId, RequestId, ReviewHash,
    pq_keys::{ACCOUNT_QR_PQ_KEYS, MAX_PQ_KEYS, PQ_KEY_INDEX_END, PqKeysRequest},
    pq_transparent::PqTransparentRequest,
};
use vault_test_host::pq_wallet::{PqWallet, Receiver, Unsigned};
use zcash_address::unified::{PqReceiver, PqScheme, pq_lookup};
use zcash_protocol::consensus::NetworkType;

const COMMITMENT: AccountCommitment = AccountCommitment::new([7; 32]);
const ID: RequestId = RequestId::new([9; 32]);

fn wallet() -> PqWallet {
    PqWallet::public("").unwrap()
}

fn account() -> PqAccount {
    PqAccount {
        network: NetworkId::Testnet,
        commitment: COMMITMENT,
        seed_fingerprint: wallet().origin(0).unwrap().seed_fingerprint,
        transparent_account: wallet().account_public_key().unwrap(),
        orchard_viewing_key: wallet().orchard_viewing_key().unwrap(),
    }
}

fn request(start: u32, count: u8) -> PqKeysRequest {
    PqKeysRequest::new(ID, NetworkId::Testnet, COMMITMENT, start, count).unwrap()
}

fn payment(unsigned: &Unsigned) -> PqTransparentRequest {
    PqTransparentRequest::new(
        ID,
        NetworkId::Testnet,
        COMMITMENT,
        &unsigned.pczt,
        &[&unsigned.funding[0]],
    )
    .unwrap()
}

/// The refusal, which review and derivation must agree on.
fn refusal(account: PqAccount, request: &PqKeysRequest) -> PqError {
    let reviewed = review_keys(account, request).unwrap_err();
    let derived =
        derive_keys(wallet().seed(), account, request, ReviewHash::new([0; 32])).unwrap_err();
    assert_eq!(reviewed, derived);
    reviewed
}

#[test]
fn the_keys_are_those_of_the_upstream_signer() {
    for (start, count) in [(0, 1), (0, 10), (7, MAX_PQ_KEYS as u8)] {
        let request = request(start, count);
        let approved = review_keys(account(), &request).unwrap();
        let response = derive_keys(wallet().seed(), account(), &request, approved).unwrap();
        response.verify_binding(&request).unwrap();
        assert_eq!(
            response.public_keys(),
            wallet().public_keys(start, count.into()).unwrap()
        );
        assert_eq!(
            *response.seed_fingerprint().as_bytes(),
            account().seed_fingerprint
        );
        // Bonsai, regular.
        assert_eq!((response.scheme(), response.profile()), (1, 0));
    }
}

#[test]
fn the_last_range_is_whole() {
    let request = request(PQ_KEY_INDEX_END - 2, 2);
    let approved = review_keys(account(), &request).unwrap();
    let response = derive_keys(wallet().seed(), account(), &request, approved).unwrap();
    assert_eq!(
        response.public_keys(),
        wallet().public_keys(PQ_KEY_INDEX_END - 2, 2).unwrap()
    );
}

#[test]
fn a_coin_paid_to_an_exported_key_can_be_spent() {
    let wallet = wallet();
    let keys = request(2, 3);
    let approved = review_keys(account(), &keys).unwrap();
    let response = derive_keys(wallet.seed(), account(), &keys, approved).unwrap();
    for (key_index, key) in (response.start_index()..).zip(response.public_keys()) {
        let mut spend = wallet.payment().unwrap();
        spend.inputs[0] = wallet.input(key_index).unwrap();
        spend.inputs[0].exported_key = Some(*key);
        let unsigned = wallet.build(&spend).unwrap();
        let request = payment(&unsigned);
        let approved = review(account(), &request).unwrap().hash();
        let signed = sign(wallet.seed(), account(), &request, approved).unwrap();
        let signature = &signed.signatures()[0];
        assert_eq!(
            unsigned
                .complete(&[(signature.input_index(), signature.signature())])
                .unwrap(),
            wallet.sign_itself(&unsigned).unwrap()
        );
    }
}

/// The receive address of the public test mnemonic ("abandon" 23 times, then "art", with
/// no passphrase), for comparison with a wallet restored from it.
const PUBLIC_RECEIVE_ADDRESS: &str = "tutest1lfqxvuzmsd6f5x5ce9dqjmmvjlrnvtmkytmhlr38wmwyf83kvfr6xsespxj9pqjg3eqq6av0duancpkwwcknddvy";

/// The commitment is computed here, because the test wallet uses the library under test.
#[test]
fn the_receive_address_is_the_first_key_and_a_coin_paid_to_it_can_be_spent() {
    let wallet = wallet();
    let address = receive_address(wallet.seed(), &account()).unwrap();
    println!("Testnet receive address of the public test mnemonic: {address}");
    assert_eq!(address, PUBLIC_RECEIVE_ADDRESS);
    // The script that spends the first key: push it, then OP_CHECKPQSIG.
    let script = [&[40], &wallet.public_keys(0, 1).unwrap()[0][..], &[0xba]].concat();
    let first: [u8; 32] = blake2b_simd::Params::new()
        .hash_length(32)
        .personal(b"ZcashIP273Script")
        .hash(&script)
        .as_bytes()
        .try_into()
        .unwrap();
    let shown = pq_lookup::parse(&address, NetworkType::Test).unwrap();
    assert_eq!(shown.scheme(), PqScheme::Bonsai);
    assert_eq!(*shown.commitment(), first);
    assert_eq!(shown.canonical(), address);

    // A coin at the first key, whose change the wallet pays to the shown address.
    let mut spend = wallet.payment().unwrap();
    spend.outputs[1].to = Receiver::PqTransparent(*shown.commitment());
    let unsigned = wallet.build(&spend).unwrap();
    assert!(unsigned.funding[0].windows(32).any(|bytes| bytes == first));
    let request = payment(&unsigned);
    let review = review(account(), &request).unwrap();
    assert_eq!(review.outputs()[1].address(), address);
    let signed = sign(wallet.seed(), account(), &request, review.hash()).unwrap();
    let signature = &signed.signatures()[0];
    assert_eq!(
        unsigned
            .complete(&[(signature.input_index(), signature.signature())])
            .unwrap(),
        wallet.sign_itself(&unsigned).unwrap()
    );
}

/// Key 0 of account 0 of the public seed 00..1f, from the wallet recovery vectors at
/// zakura-core/wallet-libraries fcfa779f
/// (`librustzcash/zcash_client_backend/src/pq_transparent/bonsai_recovery_vectors.txt`).
/// Testnet and Regtest share the keys, so the Regtest encoding is the vector's address.
#[test]
fn the_receive_address_matches_the_wallet_recovery_vector() {
    let seed: Vec<u8> = (0..32).collect();
    let account = PqAccount {
        seed_fingerprint: zip32::fingerprint::SeedFingerprint::from_seed(&seed)
            .unwrap()
            .to_bytes(),
        ..account()
    };
    let address = receive_address(&seed, &account).unwrap();
    let shown = pq_lookup::parse(&address, NetworkType::Test).unwrap();
    let commitment: String = shown
        .commitment()
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect();
    assert_eq!(
        commitment,
        "6ae42241229eec55adbbbad833c7fbd1fb71a817f43fb4da53b4f38231eb701f"
    );
    assert_eq!(
        pq_lookup::encode(
            NetworkType::Regtest,
            PqReceiver::new(PqScheme::Bonsai, *shown.commitment())
        ),
        "turegtest1xs9m8n8cwkmzva7r0rgtjz68zq8y9twntpnwl2x3y30fauqmgcjfh8d2qeey58k9849mnfynzwywuyperc9j4usx"
    );
}

#[test]
fn the_receive_address_is_refused_on_mainnet_and_for_another_seed() {
    let mainnet = PqAccount {
        network: NetworkId::Mainnet,
        ..account()
    };
    assert_eq!(
        receive_address(wallet().seed(), &mainnet).unwrap_err(),
        PqError::WrongNetwork
    );
    let other = PqWallet::public("other").unwrap();
    assert_eq!(
        receive_address(other.seed(), &account()).unwrap_err(),
        PqError::KeyOrigin
    );
}

/// An account QR carries keys 0 and 1, derived as a request for them would be.
#[test]
fn the_account_qr_keys_are_the_first_two_and_key_0_is_the_receive_address() {
    let wallet = wallet();
    let keys = account_keys(wallet.seed(), &account()).unwrap();
    assert_eq!(ACCOUNT_QR_PQ_KEYS, 2);
    assert_eq!(keys.public_keys(), wallet.public_keys(0, 2).unwrap());
    assert_eq!(
        (keys.scheme(), keys.profile(), keys.start_index()),
        (1, 0, 0)
    );
    let request = request(0, ACCOUNT_QR_PQ_KEYS);
    let approved = review_keys(account(), &request).unwrap();
    let response = derive_keys(wallet.seed(), account(), &request, approved).unwrap();
    assert_eq!(keys.public_keys(), response.public_keys());
    // Key 0 is the key behind the receive address.
    let script = [&[40], &keys.public_keys()[0][..], &[0xba]].concat();
    let shown = pq_lookup::parse(
        &receive_address(wallet.seed(), &account()).unwrap(),
        NetworkType::Test,
    )
    .unwrap();
    assert_eq!(
        shown.commitment(),
        blake2b_simd::Params::new()
            .hash_length(32)
            .personal(b"ZcashIP273Script")
            .hash(&script)
            .as_bytes()
    );
}

#[test]
fn the_account_qr_keys_are_refused_on_mainnet_and_for_another_seed() {
    let mainnet = PqAccount {
        network: NetworkId::Mainnet,
        ..account()
    };
    assert_eq!(
        account_keys(wallet().seed(), &mainnet).unwrap_err(),
        PqError::WrongNetwork
    );
    let other = PqWallet::public("other").unwrap();
    assert_eq!(
        account_keys(other.seed(), &account()).unwrap_err(),
        PqError::KeyOrigin
    );
}

#[test]
fn mainnet_and_other_accounts_are_refused() {
    let mainnet = PqAccount {
        network: NetworkId::Mainnet,
        ..account()
    };
    let mainnet_request = PqKeysRequest::new(ID, NetworkId::Mainnet, COMMITMENT, 0, 1).unwrap();
    for (account, request) in [
        (mainnet, request(0, 1)),
        (account(), mainnet_request),
        (mainnet, mainnet_request),
    ] {
        assert_eq!(refusal(account, &request), PqError::WrongNetwork);
    }
    let other = PqAccount {
        commitment: AccountCommitment::new([8; 32]),
        ..account()
    };
    assert_eq!(refusal(other, &request(0, 1)), PqError::WrongAccount);
}

#[test]
fn an_approval_exports_only_the_request_it_reviewed() {
    let approved = review_keys(account(), &request(0, 10)).unwrap();
    for other in [
        request(1, 10),
        request(0, 9),
        PqKeysRequest::new(
            RequestId::new([10; 32]),
            NetworkId::Testnet,
            COMMITMENT,
            0,
            10,
        )
        .unwrap(),
    ] {
        assert_eq!(
            derive_keys(wallet().seed(), account(), &other, approved).unwrap_err(),
            PqError::ReviewChanged
        );
    }
    // Another seed refuses the approved request itself.
    let other = PqWallet::public("other").unwrap();
    assert_eq!(
        derive_keys(other.seed(), account(), &request(0, 10), approved).unwrap_err(),
        PqError::KeyOrigin
    );
}

#[test]
fn an_approval_of_one_kind_never_approves_the_other() {
    let wallet = wallet();
    // Both requests have one id and account.
    let keys = request(0, 1);
    let payment = payment(&wallet.build(&wallet.payment().unwrap()).unwrap());
    let keys_approved = review_keys(account(), &keys).unwrap();
    let payment_approved = review(account(), &payment).unwrap().hash();
    assert_ne!(keys_approved, payment_approved);
    assert_eq!(
        sign(wallet.seed(), account(), &payment, keys_approved).unwrap_err(),
        PqError::ReviewChanged
    );
    assert_eq!(
        derive_keys(wallet.seed(), account(), &keys, payment_approved).unwrap_err(),
        PqError::ReviewChanged
    );
}
