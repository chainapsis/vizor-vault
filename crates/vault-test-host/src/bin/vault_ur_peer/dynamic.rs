//! Reconstruct the single public Wallet bonsai/vault/tests.rs::pay fixture.
//! The only host-supplied field used to build this reference is the request ID.
use super::*;
use transparent::{address::TransparentAddress, bundle::OutPoint, pq::ParameterSet};
use zcash_client_backend::pq_transparent::payment::{
    self, Destination, PaymentAmount, SelectedCoin,
};
use zcash_primitives::transaction::{
    Authorized, TransactionData,
    fees::zip317::*,
    pq::pczt::KeyOrigin,
    v7::{PqParts, PqTxOut, V7Fields, pq_outpoint},
};
use zcash_protocol::{
    consensus::{BlockHeight, BranchId, NetworkType, NetworkUpgrade, Parameters, TestNetwork},
    value::Zatoshis,
};
#[derive(Clone)]
struct TestSchedule;
impl Parameters for TestSchedule {
    fn network_type(&self) -> NetworkType {
        NetworkType::Test
    }
    fn activation_height(&self, upgrade: NetworkUpgrade) -> Option<BlockHeight> {
        if upgrade == NetworkUpgrade::Nu8 {
            Some(4_708_038u32.into())
        } else {
            TestNetwork.activation_height(upgrade)
        }
    }
}
pub(super) fn reference(request_id: vault_protocol::RequestId) -> R<(PqTransparentRequest, u64)> {
    let wallet = vault_test_host::pq_wallet::PqWallet::public("").map_err(|_| DENY)?;
    let key = wallet.origin(0).map_err(|_| DENY)?;
    let coin = PqTxOut::new(
        Zatoshis::const_from_u64(1_000_000),
        ParameterSet::Bonsai,
        wallet.commitment(0).map_err(|_| DENY)?,
    );
    let funding = TransactionData::<Authorized>::from_parts_v7_with_pq(
        BranchId::Nu8,
        0,
        0.into(),
        Some(transparent::bundle::Bundle {
            vin: vec![transparent::bundle::TxIn::from_parts(
                OutPoint::new([7; 32], 0),
                transparent::address::Script::default(),
                u32::MAX,
            )],
            vout: vec![],
            authorization: transparent::bundle::Authorized,
        }),
        None,
        None,
        None,
        V7Fields::default(),
        Some(PqParts::from_parts(vec![], vec![coin.clone()])),
    )
    .map_err(|_| DENY)?
    .freeze()
    .map_err(|_| DENY)?;
    let mut raw = Vec::new();
    funding.write(&mut raw).map_err(|_| DENY)?;
    let selected = SelectedCoin::PqTransparent {
        outpoint: pq_outpoint(funding.txid(), 0, 0).ok_or(DENY)?,
        coin,
        public_key: key.public_key,
        origin: KeyOrigin::new(
            key.seed_fingerprint,
            333,
            vec![1, 0, 0, 0],
            key.scheme,
            key.mode,
        ),
    };
    let dest = Destination::Legacy {
        network: NetworkType::Test,
        address: TransparentAddress::PublicKeyHash([0x74; 20]),
    };
    // Wallet's ZIP 317 revision 3 rule for every Quantum-Safe payment: the
    // standard sizes with the NU7 marginal fee.
    let rule = FeeRule::standard().with_marginal_fee(Zatoshis::const_from_u64(1000));
    let q = payment::propose(
        &TestSchedule,
        4_800_001u32.into(),
        &[selected],
        &dest,
        PaymentAmount::Exact(Zatoshis::const_from_u64(100_000)),
        None,
        &rule,
    )
    .map_err(|_| DENY)?;
    let a = signer()?.account_export().map_err(|_| DENY)?;
    Ok((
        PqTransparentRequest::new(
            request_id,
            N,
            a.account_commitment,
            &q.pczt.serialize(),
            &[&raw],
        )
        .map_err(|_| DENY)?,
        q.fee.into_u64(),
    ))
}

#[test]
fn dynamic_reference_is_reproducible_and_reviewable() {
    let request_id = PqTransparentRequest::decode(PQ).unwrap().request_id();
    let (req, fee) = reference(request_id).unwrap();
    let (other, _) = reference(request_id).unwrap();
    assert!(req.encode().unwrap() == other.encode().unwrap());
    let id = signer().unwrap().process_viewing_identity().unwrap();
    let review = id.review_pq_transparent(&req).unwrap();
    assert!(review.fee() == fee);
    assert_eq!(review.total_leaving(), 1_000_000);
    assert_eq!(review.recipient_count(), 2);
    let mut p = fresh();
    p.case = "pq-dynamic".into();
    let mut e = Encoder::for_pq_transparent_request(&req, 300).unwrap();
    for i in 1..=e.fragment_count() {
        assert_eq!(
            p.feed(i as u32, &e.next_fragment().unwrap()),
            Ok(if i == e.fragment_count() {
                "reviewed"
            } else {
                "progress"
            })
        )
    }
}

#[test]
fn existing_static_payment_cannot_use_dynamic_approval() {
    let req = PqTransparentRequest::decode(PQ).unwrap();
    let mut p = fresh();
    p.case = "pq-dynamic".into();
    let mut e = Encoder::for_pq_transparent_request(&req, 300).unwrap();
    for i in 1..=e.fragment_count() {
        let status = p.feed(i as u32, &e.next_fragment().unwrap());
        if i < e.fragment_count() {
            assert_eq!(status, Ok("progress"))
        } else {
            assert_eq!(status, Err(DENY))
        }
    }
    assert!(!matches!(p.state, State::Review(..) | State::Sending(_)));
}
