//! One approval signs a Bonsai payment A and the linked TEX payment B. Uses the
//! public entropy-zero BIP39 account.
use secrecy::zeroize::Zeroizing;
use vault_core::bonsai::{PqAction, PqError, PqOutputRole, PqSpend};
use vault_protocol::{
    Error, NetworkId,
    pq_transparent::{PqTransparentRequest, PqTransparentResponse},
};
use vault_store::native_vault::{VaultDraft, VaultMaterial};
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
fn one_approval_signs_both_transactions() {
    for (network, own) in [(NetworkId::Mainnet, true), (NetworkId::Testnet, false)] {
        let wallet = PqWallet::public_on(network, "").unwrap();
        let pair = wallet.linked_tex(own).unwrap();
        let vault = material(network);
        let account = vault.account_export().unwrap().account_commitment;
        let identity = vault.process_viewing_identity().unwrap();
        let request = pair.request(network, account, &pair.child.pczt);
        let review = identity.review_pq_transparent(&request).unwrap();
        assert!(matches!(review.spend(), PqSpend::LinkedTex { inputs: 1.. }));
        assert_eq!(review.action(), PqAction::TexPayment);
        assert_eq!(review.outputs()[0].role(), PqOutputRole::Intermediate);
        assert_eq!(
            review.outputs().last().unwrap().role(),
            PqOutputRole::Recipient
        );
        assert_eq!(
            review.headline_value(),
            pair.payment.coins[0].value - pair.child.fee
        );
        assert_eq!(review.fee(), pair.parent.fee + pair.child.fee);
        assert_eq!(review.total_leaving(), review.input_value());
        assert_eq!(review.recipient_count(), 1 + usize::from(own));
        if own {
            assert_eq!(review.outputs()[1].role(), PqOutputRole::OwnAddressPayment);
        }

        let response = sign(&request);
        // A retry of the same request yields the same response.
        assert_eq!(response, sign(&request));
        let parent: Vec<_> = response
            .signatures()
            .iter()
            .map(|value| (value.input_index(), value.signature()))
            .collect();
        assert_eq!(
            pair.parent.complete(&parent).unwrap(),
            wallet.sign_itself(&pair.parent).unwrap()
        );
        let [child] = response.transparent_signatures() else {
            panic!("one signature for B")
        };
        assert_eq!(
            pair.child
                .complete_coins(&[child.compact().unwrap()])
                .unwrap(),
            wallet.sign_coins_itself(&pair.child).unwrap().1
        );

        // The Wallet refuses a response that does not answer the linked request in full.
        let standalone = PqTransparentResponse::new(&request, response.signatures().to_vec())
            .unwrap()
            .encode()
            .unwrap();
        assert_eq!(
            PqTransparentResponse::decode(&standalone)
                .unwrap()
                .verify_binding(&request),
            Err(Error::RequestBindingMismatch)
        );
    }
}

#[test]
fn an_approval_signs_only_the_child_it_reviewed() {
    let network = NetworkId::Testnet;
    let wallet = PqWallet::public("").unwrap();
    let pair = wallet.linked_tex(false).unwrap();
    let vault = material(network);
    let account = vault.account_export().unwrap().account_commitment;
    let identity = vault.process_viewing_identity().unwrap();
    let request = pair.request(network, account, &pair.child.pczt);
    let reviewed = identity.review_pq_transparent(&request).unwrap().hash();
    let mut changed = pair.payment.clone();
    changed.outputs[0].to = Receiver::PublicKeyHash([0x64; 20]);
    for other in [
        wallet.tex_child(&changed, [0x64; 20], 10_000).unwrap(),
        wallet
            .tex_child(&pair.payment, pair.recipient, 10_001)
            .unwrap(),
    ] {
        // A different but valid B is its own payment, with its own review.
        let other = pair.request(network, account, &other.pczt);
        let review = identity.review_pq_transparent(&other).unwrap();
        assert_eq!(review.action(), PqAction::TexPayment);
        assert_ne!(review.hash(), reviewed);
        assert!(
            identity
                .prepare_pq_transparent(other)
                .unwrap()
                .approve(reviewed)
                .is_err()
        );
    }
}

#[test]
fn reject_a_child_that_does_not_spend_the_intermediate() {
    let network = NetworkId::Testnet;
    let wallet = PqWallet::public("").unwrap();
    let pair = wallet.linked_tex(false).unwrap();
    let vault = material(network);
    let account = vault.account_export().unwrap().account_commitment;
    let identity = vault.process_viewing_identity().unwrap();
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
            identity
                .review_pq_transparent(&pair.request(network, account, &other.pczt))
                .unwrap_err(),
            PqError::ReviewChanged,
            "{field}"
        );
    }
}
