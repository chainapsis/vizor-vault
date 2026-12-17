//! Both approvals use the public entropy-zero BIP39 account.
use secrecy::zeroize::Zeroizing;
use vault_protocol::{
    NetworkId,
    pq_transparent::{PqTransparentRequest, PqTransparentResponse},
};
use vault_store::native_vault::{
    VaultDraft, VaultMaterial,
    pq_transparent::{PqAction, PqError, PqOutputRole},
};
use vault_test_host::pq_wallet::{PqWallet, Receiver};

fn material(network: NetworkId) -> VaultMaterial {
    let mut words = [0; 24];
    words[23] = 102;
    VaultDraft::restore_for_network(&words, network)
        .unwrap()
        .complete_restore()
        .unwrap()
}

fn sign(request: &PqTransparentRequest) -> PqTransparentResponse {
    let vault = material(request.network());
    let identity = vault.process_viewing_identity().unwrap();
    let raw = request.encode().unwrap();
    let prepared = identity
        .prepare_pq_transparent(PqTransparentRequest::decode(&raw).unwrap())
        .unwrap();
    let hash = prepared.review().hash();
    let op = prepared.approve(hash).unwrap();
    let lease = Zeroizing::new(*op.lease_bytes());
    let signed = vault
        .finish_pq_transparent_authorized(op, &lease, None, &identity)
        .unwrap();
    let response = PqTransparentResponse::decode(&signed.encode().unwrap()).unwrap();
    response.verify_binding(request).unwrap();
    response
}

#[test]
fn complete_both_legs_and_retry_child_from_fresh_custody() {
    for (network, own) in [(NetworkId::Mainnet, true), (NetworkId::Testnet, false)] {
        let wallet = PqWallet::public_on(network, "").unwrap();
        let pair = wallet.linked_tex(own).unwrap();
        let vault = material(network);
        let account = vault.account_export().unwrap().account_commitment;
        let identity = vault.process_viewing_identity().unwrap();
        let first = pair.request(network, account, &pair.child.pczt, None);
        let review = identity.review_pq_transparent(&first).unwrap();
        assert_eq!(review.action(), PqAction::TexFunding);
        assert_eq!(review.outputs()[0].role(), PqOutputRole::Intermediate);
        assert_eq!(
            review.headline_value(),
            pair.payment.coins[0].value - pair.child.fee
        );
        assert_eq!(review.fee(), pair.parent.fee + pair.child.fee);
        assert_eq!(review.total_leaving(), review.input_value());
        if own {
            assert_eq!(review.outputs()[1].role(), PqOutputRole::OwnAddressPayment);
        }
        let a = sign(&first);
        let signed = pair
            .parent
            .complete(&[(0, a.signatures()[0].signature())])
            .unwrap();
        assert_eq!(signed, wallet.sign_itself(&pair.parent).unwrap());
        let second = pair.request(
            network,
            account,
            &pair.child.pczt,
            Some(a.tex_approval().unwrap()),
        );
        let child_review = identity.review_pq_transparent(&second).unwrap();
        assert_eq!(child_review.action(), PqAction::TexPayment);
        assert_eq!(child_review.headline_value(), review.headline_value());
        assert_ne!(review.hash(), child_review.hash());
        assert!(
            identity
                .prepare_pq_transparent(second.clone())
                .unwrap()
                .approve(review.hash())
                .is_err()
        );
        let b = sign(&second);
        assert_eq!(b, sign(&second));
        assert!(b.signatures().is_empty() && b.tex_approval().is_none());
        let sig = b.transparent_signatures()[0].signature;
        assert_eq!(
            pair.child.complete_coins(&[sig]).unwrap(),
            wallet.sign_coins_itself(&pair.child).unwrap().1
        );
    }
}

#[test]
fn reject_changed_destination_amount_or_edge() {
    let network = NetworkId::Testnet;
    let wallet = PqWallet::public("").unwrap();
    let pair = wallet.linked_tex(false).unwrap();
    let vault = material(network);
    let account = vault.account_export().unwrap().account_commitment;
    let identity = vault.process_viewing_identity().unwrap();
    let request =
        |child: &[u8], proof: Option<&[u8; 64]>| pair.request(network, account, child, proof);
    let a = sign(&request(&pair.child.pczt, None));
    let proof = a.tex_approval().unwrap();
    let check = |child: &[u8], proof: Option<&[u8; 64]>| {
        identity.review_pq_transparent(&request(child, proof))
    };
    let mut changed = pair.payment.clone();
    changed.outputs[0].to = Receiver::PublicKeyHash([0x64; 20]);
    for other in [
        wallet.tex_child(&changed, [0x64; 20], 10_000).unwrap(),
        wallet
            .tex_child(&pair.payment, pair.recipient, 10_001)
            .unwrap(),
    ] {
        check(&other.pczt, None).expect("individually valid different payment");
        assert_eq!(
            check(&other.pczt, Some(proof)).unwrap_err(),
            PqError::ReviewChanged
        );
    }
    assert_eq!(
        check(&pair.child.pczt, Some(&[0; 64])).unwrap_err(),
        PqError::ReviewChanged
    );
    for field in ["txid", "index", "value", "expiry", "script", "recipient"] {
        let mut plan = pair.payment.clone();
        let coin = &mut plan.coins[0];
        match field {
            "txid" => coin.claimed_outpoint.as_mut().unwrap().0[0] ^= 1,
            "index" => coin.claimed_outpoint.as_mut().unwrap().1 = 1,
            "value" => coin.value += 1,
            "expiry" => plan.expiry_height += 1,
            "script" => {
                coin.key = (2, 10);
                coin.derivations = vec![wallet.derivation(2, 10).unwrap()];
            }
            "recipient" => plan.outputs[0].to = Receiver::PublicKeyHash([0x64; 20]),
            _ => unreachable!(),
        }
        let other = wallet.tex_child(&plan, pair.recipient, 10_000).unwrap();
        assert_eq!(
            check(&other.pczt, None).unwrap_err(),
            PqError::ReviewChanged,
            "{field}"
        );
        assert_eq!(
            check(&other.pczt, Some(proof)).unwrap_err(),
            PqError::ReviewChanged
        );
    }
}
