//! Public keys and the address for a wallet to receive at: what they are, what they
//! can do, and every refusal.

use vizor_vault_core::bonsai::{
    PqAccount, PqError, account_keys, receive_address, sign_coin_member,
};
use vizor_vault_protocol::{NetworkId, pq_keys::ACCOUNT_QR_PQ_KEYS};
use vizor_vault_test_host::pq_wallet::Receiver;
use zcash_address::unified::{PqReceiver, PqScheme, pq_lookup};
use zcash_protocol::consensus::NetworkType;

use super::common::*;

#[test]
fn a_coin_paid_to_an_account_qr_key_can_be_spent() {
    for network in NETWORKS {
        let (wallet, account) = selected(network);
        let keys = account_keys(wallet.seed(), &account).unwrap();
        assert_eq!(account.account_index.value(), 0);
        assert_eq!(keys.start_index(), 0);
        assert_eq!(keys.public_keys().len(), 1);
        for (key_index, key) in (keys.start_index()..).zip(keys.public_keys()) {
            let mut spend = wallet.payment().unwrap();
            spend.inputs[0] = wallet.input(key_index).unwrap();
            spend.inputs[0].exported_key = Some(*key);
            let unsigned = wallet.build(&spend).unwrap();
            let member = validate(&wallet, network, &unsigned.pczt);
            let signed = sign_coin_member(
                member,
                approval(&wallet, network, &unsigned.pczt),
                wallet.seed(),
            )
            .unwrap();
            let signature = &signed[0];
            assert_eq!(
                unsigned
                    .complete(&[(signature.action_index, signature.signature.as_ref())])
                    .unwrap(),
                wallet.sign_itself(&unsigned).unwrap()
            );
        }
    }
}

/// The receive address of the public test mnemonic ("abandon" 23 times, then "art", with
/// no passphrase), for comparison with a wallet restored from it. This test pins the
/// fixture that the other crates and the iOS tests read.
fn public_receive_address() -> String {
    let fixture: serde_json::Value = serde_json::from_str(include_str!(
        "../../../../fixtures/mobile/pq-public-vault-testnet.json"
    ))
    .unwrap();
    assert_eq!(fixture["schema"], "vizor.pq-public-vault.v1");
    fixture["receiveAddress"].as_str().unwrap().to_owned()
}

/// The commitment is computed here, because the test wallet uses the library under test.
#[test]
fn the_receive_address_is_the_first_key_and_a_coin_paid_to_it_can_be_spent() {
    let wallet = wallet();
    let address = receive_address(wallet.seed(), &account()).unwrap();
    println!("Testnet receive address of the public test mnemonic: {address}");
    assert_eq!(address, public_receive_address());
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
    let member = validate(&wallet, NetworkId::Testnet, &unsigned.pczt);
    assert_eq!(member.review().outputs[1].address, address);
    let signed = sign_coin_member(
        member,
        approval(&wallet, NetworkId::Testnet, &unsigned.pczt),
        wallet.seed(),
    )
    .unwrap();
    let signature = &signed[0];
    assert_eq!(
        unsigned
            .complete(&[(signature.action_index, signature.signature.as_ref())])
            .unwrap(),
        wallet.sign_itself(&unsigned).unwrap()
    );
}

/// Key 0 of account 0 of the public seed 00..1f, from the wallet recovery vectors at
/// zakura-core/wallet-libraries baf6b11f
/// (`librustzcash/zcash_client_backend/src/pq_transparent/bonsai_recovery_vectors.txt`).
/// Testnet and Regtest share the keys; the vectors give both addresses.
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
    assert_eq!(
        address,
        "tutest1ux9j4cfx3agm4mttq5hrlphzctgqra5du9r560amh0cn6asxz9rnru9e9q0dzq93pva8x0smerkvq3qx7g7awj36"
    );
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
fn another_seed_cannot_export_keys_or_receive_addresses() {
    let other = other_wallet();
    for network in NETWORKS {
        let (_, account) = selected(network);
        assert_eq!(
            receive_address(other.seed(), &account).unwrap_err(),
            PqError::KeyOrigin
        );
        assert_eq!(
            account_keys(other.seed(), &account).unwrap_err(),
            PqError::KeyOrigin
        );
    }
}

/// An account QR carries key 0 (ZIP 333 `[0, 1)` restriction). The receive address commits to key 0.
#[test]
fn the_account_qr_keys_and_receive_address_follow_the_selected_network() {
    assert_eq!(ACCOUNT_QR_PQ_KEYS, 1);
    let [main, test] = [
        (
            NetworkId::Mainnet,
            NetworkType::Main,
            NetworkType::Test,
            "tu1",
        ),
        (
            NetworkId::Testnet,
            NetworkType::Test,
            NetworkType::Main,
            "tutest1",
        ),
    ]
    .map(|(network, expected, opposite, prefix)| {
        let (wallet, account) = selected(network);
        let keys = account_keys(wallet.seed(), &account).unwrap();
        assert!(keys.public_keys() == wallet.public_keys(0, 1).unwrap());
        assert_eq!(
            (keys.scheme(), keys.profile(), keys.start_index()),
            (1, 0, 0)
        );
        let address = receive_address(wallet.seed(), &account).unwrap();
        assert!(address.starts_with(prefix));
        assert!(pq_lookup::parse(&address, opposite).is_err());
        let shown = pq_lookup::parse(&address, expected).unwrap();
        assert_eq!(shown.scheme(), PqScheme::Bonsai);
        assert!(shown.canonical() == address);
        let script = [&[40], &keys.public_keys()[0][..], &[0xba]].concat();
        assert!(
            shown.commitment()
                == blake2b_simd::Params::new()
                    .hash_length(32)
                    .personal(b"ZcashIP273Script")
                    .hash(&script)
                    .as_bytes()
        );
        keys
    });
    for (a, b) in main.public_keys().iter().zip(test.public_keys()) {
        assert!(a != b);
    }
}

#[test]
fn exported_binding_verifies_only_for_the_selected_account_and_ordered_keys() {
    use secp256k1::{Message, ecdsa};
    use transparent::keys::{AccountPubKey, NonHardenedChildIndex, TransparentKeyScope};
    use vizor_vault_protocol::{AccountCommitment, pq_keys::AccountPqKeys};

    for network in NETWORKS {
        let (wallet, account) = selected(network);
        let keys = account_keys(wallet.seed(), &account).unwrap();
        let encoded = keys.binding_signature().unwrap();
        let mut signature = ecdsa::Signature::from_compact(encoded).unwrap();
        signature.normalize_s();
        assert!(&signature.serialize_compact() == encoded);
        let public = AccountPubKey::deserialize(&account.transparent_account).unwrap();
        let child = |index| {
            public
                .derive_address_pubkey(
                    TransparentKeyScope::EXTERNAL,
                    NonHardenedChildIndex::from_index(index).unwrap(),
                )
                .unwrap()
        };
        let verifies = |keys: &AccountPqKeys, commitment: &AccountCommitment, index| {
            let message = Message::from_digest(keys.binding_digest(commitment).unwrap());
            ecdsa::verify(&signature, message, &child(index)).is_ok()
        };
        assert!(verifies(&keys, &account.commitment, 0));
        assert!(!verifies(&keys, &account.commitment, 1));
        assert!(!verifies(&keys, &COMMITMENT, 0));
        // The account exports only index zero. Reversing a singleton does
        // not change the signed message. Substitute index one at equal length.
        let mut pair = wallet.public_keys(0, 2).unwrap();
        let changed = vec![pair[1]];
        let ordered = AccountPqKeys::new(pair.clone()).unwrap();
        pair.reverse();
        let reversed = AccountPqKeys::new(pair).unwrap();
        assert!(
            ordered.binding_digest(&account.commitment).unwrap()
                != reversed.binding_digest(&account.commitment).unwrap()
        );
        assert!(!verifies(
            &AccountPqKeys::new(changed).unwrap(),
            &account.commitment,
            0
        ));
        let other =
            vizor_vault_test_host::pq_wallet::PqWallet::public_on(network, "other").unwrap();
        let replacement = AccountPqKeys::new(other.public_keys(0, 2).unwrap()).unwrap();
        assert!(!verifies(&replacement, &account.commitment, 0));
    }
}

#[test]
fn verified_quantum_safe_key_accepts_only_the_key_this_account_signed() {
    use secp256k1::{Message, ecdsa};
    use transparent::keys::{AccountPrivKey, NonHardenedChildIndex};
    use vizor_vault_core::{Error, signing_account::SigningAccountContext};
    use vizor_vault_protocol::pq_keys::AccountPqKeys;

    // Negating S gives the equivalent signature that verification must refuse.
    fn high_s(signature: &[u8; 64]) -> [u8; 64] {
        let mut high = *signature;
        let s = secp256k1::SecretKey::from_secret_bytes(high[32..].try_into().unwrap()).unwrap();
        high[32..].copy_from_slice(&s.negate().to_secret_bytes());
        high
    }

    for network in NETWORKS {
        let (wallet, account) = selected(network);
        let export =
            vizor_vault_test_host::round_fixture::account_from_seed(network, wallet.seed())
                .unwrap();
        let check = |keys: Option<AccountPqKeys>| {
            let mut export = export.clone();
            export.pq_keys = keys;
            SigningAccountContext::from_account_export(&export)
                .unwrap()
                .verified_quantum_safe_key()
        };
        let refused = |keys| matches!(check(Some(keys)), Err(Error::InvalidQuantumSafeKey));

        let keys = account_keys(wallet.seed(), &account).unwrap();
        let key = keys.public_keys()[0];
        let signature = *keys.binding_signature().unwrap();
        let signed = |keys: Vec<_>, signature| {
            AccountPqKeys::new(keys)
                .unwrap()
                .with_binding_signature(signature)
        };

        assert!(matches!(check(None), Ok(None)));
        assert!(matches!(check(Some(keys)), Ok(Some(checked)) if checked == key));

        assert!(refused(AccountPqKeys::new(vec![key]).unwrap()));
        assert!(refused(signed(vec![key], [0; 64])));
        assert!(refused(signed(vec![key], [0xff; 64])));
        let mut changed = signature;
        changed[63] ^= 1;
        assert!(refused(signed(vec![key], changed)));
        let high = high_s(&signature);
        let mut normalized = ecdsa::Signature::from_compact(&high).unwrap();
        normalized.normalize_s();
        assert!(normalized.serialize_compact() == signature && high != signature);
        assert!(refused(signed(vec![key], high)));

        // Another key of the same account under the signature for key zero.
        let pair = wallet.public_keys(0, 2).unwrap();
        assert!(refused(signed(vec![pair[1]], signature)));
        // More keys than Vault exports, with this account's signature over the list.
        let signer = AccountPrivKey::from_seed(
            &vizor_vault_core::consensus_parameters::network_parameters(network),
            wallet.seed(),
            zip32::AccountId::ZERO,
        )
        .unwrap()
        .derive_external_secret_key(NonHardenedChildIndex::ZERO)
        .unwrap();
        let sign = |keys: &[_]| {
            let digest = AccountPqKeys::new(keys.to_vec())
                .unwrap()
                .binding_digest(&account.commitment)
                .unwrap();
            ecdsa::sign(Message::from_digest(digest), &signer).serialize_compact()
        };
        assert!(sign(&[key]) == signature);
        let pair_signature = sign(&pair);
        assert!(refused(signed(pair, pair_signature)));

        // A key that another account signed correctly for itself.
        let (other, other_account) = selected_with(network, "other");
        let foreign = account_keys(other.seed(), &other_account).unwrap();
        let foreign_key = foreign.public_keys()[0];
        assert!(refused(foreign));
        assert!(refused(signed(vec![foreign_key], signature)));
    }
}

fn approval(
    wallet: &vizor_vault_test_host::pq_wallet::PqWallet,
    network: NetworkId,
    bytes: &[u8],
) -> vizor_vault_core::signing_round_verification::ApprovedPaymentMember {
    use vizor_vault_core::{
        signing_account::SigningAccountContext,
        signing_round_verification::{SigningRoundLimits, prepare_request},
        spend::SpendPolicy,
    };
    use vizor_vault_protocol::{
        RequestId, SigningRequest, logical_manifest::LogicalOperationId, signing_round::*,
    };
    let export =
        vizor_vault_test_host::round_fixture::account_from_seed(network, wallet.seed()).unwrap();
    let context = SigningAccountContext::from_account_export(&export).unwrap();
    let request = SigningRequest::new(
        RequestId::new([9; 32]),
        network,
        export.account_commitment,
        bytes.to_vec(),
    )
    .unwrap();
    let round = SigningRoundRequest::new(
        LogicalOperationId::new([1; 32]),
        network,
        export.account_commitment,
        vec![SigningRoundRequestChild::new(0, request)],
    )
    .unwrap();
    let checked = prepare_request(
        &context,
        SpendPolicy::provisional_exact(network, vizor_vault_core::SupportedConsensusBranch::Nu8),
        round,
        SigningRoundLimits::for_signing_request().unwrap(),
    )
    .unwrap();
    checked
        .review()
        .approved_payment_member(checked.review().binding(), 0)
        .unwrap()
}
