use super::*;
use crate::{
    signing_account::SigningAccountContext,
    signing_member::SigningMemberRef,
    signing_round_verification::{
        SigningRoundLimits, SigningRoundPrepareError, SigningRoundReviewBinding,
        compute_candidate_review, prepare_request,
    },
};
use vault_protocol::{ActionSignature, logical_manifest::LogicalOperationId, signing_round::*};
use vault_test_host::pq_wallet::{COIN_VALUE, PqWallet};

fn fixture() -> (
    PqWallet,
    SigningAccountContext,
    SpendPolicy,
    SigningRoundLimits,
) {
    let w = PqWallet::public("").unwrap();
    let export =
        vault_test_host::round_fixture::account_from_seed(NetworkId::Testnet, w.seed()).unwrap();
    (
        w,
        SigningAccountContext::from_account_export(&export).unwrap(),
        SpendPolicy::provisional_exact(NetworkId::Testnet, crate::SupportedConsensusBranch::Nu8),
        SigningRoundLimits::for_signing_request().unwrap(),
    )
}
fn round(c: &SigningAccountContext, bytes: &[&[u8]]) -> SigningRoundRequest {
    let account = c.account_context().account_commitment();
    let children = bytes
        .iter()
        .enumerate()
        .map(|(i, b)| {
            SigningRoundRequestChild::new(
                i as u32,
                SigningRequest::new(
                    RequestId::new([i as u8 + 1; 32]),
                    NetworkId::Testnet,
                    account,
                    b.to_vec(),
                )
                .unwrap(),
            )
        })
        .collect();
    SigningRoundRequest::new(
        LogicalOperationId::new([9; 32]),
        NetworkId::Testnet,
        account,
        children,
    )
    .unwrap()
}
#[test]
fn every_bonsai_field_and_order_bind_the_independent_review() {
    let (w, c, p, l) = fixture();
    let mut payment = w.payment().unwrap();
    payment.inputs.push(w.input(1).unwrap());
    let r = round(&c, &[&w.build(&payment).unwrap().pczt]);
    let member = || {
        c.validate_member(p, r.children()[0].request(), SpendScope::Single)
            .unwrap()
    };
    let binding = |m: &ValidatedSpend| -> SigningRoundReviewBinding {
        compute_candidate_review(&r, &[(0, SigningMemberRef::Payment(m))], &l)
            .unwrap()
            .binding()
    };
    let original = binding(&member());
    for field in 0..9 {
        let mut m = member();
        assert_eq!(m.review.shielded_sighash, [0; 32]);
        let inputs = &mut m.review.quantum_safe_inputs;
        let row = &mut inputs[0];
        match field {
            0 => row.receiver_kind = ReceiverKind::Transparent,
            1 => row.action_index += 1,
            2 => row.prevout_txid[0] ^= 1,
            3 => row.prevout_index += 20,
            4 => row.value_zat += 1,
            5 => row.commitment[0] ^= 1,
            6 => row.key_index += 1,
            7 => row.digest[0] ^= 1,
            _ => inputs.swap(0, 1),
        }
        // Keep Hreq, the verified graph and every other review fact fixed.
        m.review_hash = ReviewHash::new(hash_review(&m.review).unwrap());
        if field == 4 {
            // Altering a value also invalidates conservation. Hold the aggregate
            // constant to isolate the member hash in the independent binding.
            m.review.quantum_safe_inputs[0].value_zat -= 1;
        }
        assert_ne!(original, binding(&m), "{field}");
        if field == 4 {
            m.review.quantum_safe_inputs[0].value_zat += 1;
        }
        assert!(bonsai::sign_coin_member(m, w.seed()).is_err());
    }
}
#[test]
fn ironwood_binding_only_with_a_bundle() {
    let (w, c, p, l) = fixture();
    let mut hashes = vec![];
    for (plan, shielded) in [(w.shield().unwrap(), true), (w.payment().unwrap(), false)] {
        let r = round(&c, &[&w.build(&plan).unwrap().pczt]);
        let prepared = prepare_request(&c, p, r, l).unwrap();
        let review = prepared
            .member_reviews()
            .next()
            .unwrap()
            .1
            .payment()
            .unwrap();
        assert_eq!(review.shielded_sighash != [0; 32], shielded);
        hashes.push(prepared.review().binding());
    }
    assert_ne!(hashes[0], hashes[1]);
}
#[test]
fn sixteen_coin_round_verifies_and_selects_the_large_response_budget() {
    let (w, c, p, l) = fixture();
    let (_, signed, original) = vault_test_host::pq_wallet::pq16_fixture().unwrap();
    let r = round(&c, &[&original.pczt]);
    let checked = prepare_request(&c, p, r.clone(), l).unwrap();
    let projected = checked.response_projection(600).unwrap();
    assert_eq!(projected.fragment_count(), 209);
    let signatures = signed
        .signatures()
        .iter()
        .map(|s| ActionSignature {
            pool: PoolId::QuantumSafe,
            action_index: s.input_index(),
            signature: s.signature().into(),
        })
        .collect();
    let response = SigningRoundResponse::new(
        &r,
        ReviewHash::new(*checked.review().binding().as_bytes()),
        vec![SigningRoundResponseItem::new(signatures)],
    )
    .unwrap();
    let mut body = response.encode().unwrap();
    assert_eq!(body.len(), projected.canonical_bytes());
    let encoder =
        vault_protocol::UrFragmentEncoder::for_signing_round_response(&response, 600).unwrap();
    let mut ordinary = SigningRoundResponseReassembler::for_pending_untimed(false);
    let mut wide = SigningRoundResponseReassembler::for_pending_untimed(true);
    let now = std::time::Duration::ZERO;
    for n in 1..=209 {
        let frame = Zeroizing::new(encoder.fragment_with_sequence(n).unwrap());
        if n == 1 {
            assert!(ordinary.receive(&frame, now).is_err());
        }
        let result = wide.receive(&frame, now).unwrap();
        if n == 209 {
            assert!(matches!(result,SigningRoundResponseReceiveStatus::Complete(r) if *r==response))
        }
    }
    checked.verify_response(&body).unwrap();
    *body.last_mut().unwrap() ^= 1;
    assert!(
        prepare_request(&c, p, r, l)
            .unwrap()
            .verify_response(&body)
            .is_err()
    );
    let mut plan = w.payment().unwrap();
    plan.inputs[0].claimed_outpoint = Some(([42; 32], 0));
    let other = w.build(&plan).unwrap();
    assert!(matches!(
        prepare_request(&c, p, round(&c, &[&original.pczt, &other.pczt]), l),
        Err(SigningRoundPrepareError::ResourceLimit)
    ));
}
#[test]
fn tex_needs_both_legs_and_only_the_ordinary_output_is_intermediate() {
    let (w, c, p, l) = fixture();
    let pair = w.linked_tex(true).unwrap();
    let a = &pair.parent.pczt;
    let b = &pair.child.pczt;
    for bytes in [a, b] {
        assert!(matches!(
            prepare_request(&c, p, round(&c, &[bytes]), l),
            Err(SigningRoundPrepareError::Graph)
        ))
    }
    let r = round(&c, &[a, b]);
    let checked = prepare_request(&c, p, r, l).unwrap();
    assert_eq!(
        checked.response_projection(600).unwrap().canonical_bytes(),
        8034
    );
    assert_eq!(
        checked.review().verified_intermediates()[0].action_index(),
        0
    );
    let parent = checked
        .member_reviews()
        .next()
        .unwrap()
        .1
        .payment()
        .unwrap();
    assert_eq!(parent.outputs[1].action_index, 1);
    assert_eq!(parent.outputs[1].role, OutputRole::ClaimedOwnPayment);
    assert_eq!(parent.outputs[1].receiver_kind, ReceiverKind::QuantumSafe);
    assert_eq!(checked.review().total_leaving_zat(), COIN_VALUE);
    let r = round(&c, &[a, b]);
    let children = r
        .children()
        .iter()
        .map(|child| {
            let member = c
                .validate_member(p, child.request(), SpendScope::Single)
                .unwrap();
            SigningRoundResponseItem::new(bonsai::sign_coin_member(member, w.seed()).unwrap())
        })
        .collect();
    let response = SigningRoundResponse::new(
        &r,
        ReviewHash::new(*checked.review().binding().as_bytes()),
        children,
    )
    .unwrap();
    checked
        .verify_response(&response.encode().unwrap())
        .unwrap();
}
#[test]
fn move_in_signatures_verify_only_for_the_original_request() {
    let (w, c, p, l) = fixture();
    let unsigned = w.build(&w.move_in(2).unwrap()).unwrap();
    let r = round(&c, &[&unsigned.pczt]);
    let checked = prepare_request(&c, p, r.clone(), l).unwrap();
    let (signed, _) = w.sign_coins_itself(&unsigned).unwrap();
    let signatures = signed
        .into_iter()
        .enumerate()
        .map(|(i, s)| ActionSignature {
            pool: PoolId::Transparent,
            action_index: i as u32,
            signature: s.into(),
        })
        .collect();
    let response = SigningRoundResponse::new(
        &r,
        ReviewHash::new(*checked.review().binding().as_bytes()),
        vec![SigningRoundResponseItem::new(signatures)],
    )
    .unwrap();
    let mut body = response.encode().unwrap();
    assert_eq!(
        body.len(),
        checked.response_projection(600).unwrap().canonical_bytes()
    );
    assert_eq!(
        response.limit(),
        vault_protocol::signing_limits::ORDINARY_RESPONSE
    );
    checked.verify_response(&body).unwrap();
    *body.last_mut().unwrap() ^= 1;
    assert!(
        prepare_request(&c, p, r, l)
            .unwrap()
            .verify_response(&body)
            .is_err()
    );
}

#[test]
fn duplicate_and_in_round_quantum_safe_outpoints_fail_closed() {
    let (w, c, p, l) = fixture();
    let first = w.build(&w.payment().unwrap()).unwrap();
    let a = c
        .validate_member(p, &request_for(&c, &first.pczt), SpendScope::Single)
        .unwrap();
    let i = &a.review.quantum_safe_inputs[0];
    for point in [(i.prevout_txid, i.prevout_index), (*a.effect_hash(), 1)] {
        for mut plan in [w.move_in(1).unwrap(), w.payment().unwrap()] {
            if plan.inputs.is_empty() {
                plan.coins[0].claimed_outpoint = Some(point)
            } else {
                plan.inputs[0].claimed_outpoint = Some(point)
            }
            let second = w.build(&plan).unwrap();
            assert!(matches!(
                prepare_request(&c, p, round(&c, &[&first.pczt, &second.pczt]), l),
                Err(SigningRoundPrepareError::Graph)
            ));
        }
    }
    let mut plan = w.payment().unwrap();
    plan.inputs[0].claimed_outpoint = Some(([77; 32], 1));
    let second = w.build(&plan).unwrap();
    prepare_request(&c, p, round(&c, &[&first.pczt, &second.pczt]), l).unwrap();
}
fn request_for(c: &SigningAccountContext, bytes: &[u8]) -> SigningRequest {
    round(c, &[bytes]).children()[0].request().clone()
}
#[test]
fn false_spent_value_signs_only_the_claimed_digest_and_fails_wallet_verification() {
    let (w, c, p, _) = fixture();
    let mut plan = w.payment().unwrap();
    plan.inputs[0].claimed_value = Some(COIN_VALUE - 1);
    let unsigned = w.build(&plan).unwrap();
    let m = c
        .validate_member(p, &request_for(&c, &unsigned.pczt), SpendScope::Single)
        .unwrap();
    let signatures = bonsai::sign_coin_member(m, w.seed()).unwrap();
    assert!(unsigned.complete(&[(0, &signatures[0].signature)]).is_err());

    // Hold the transaction fixed. Only replace the claimed coin with the
    // actual spent output as a consensus verifier would.
    let params = crate::consensus_parameters::network_parameters(p.network);
    let mut pczt = V3Pczt::parse(
        &unsigned.pczt,
        &params,
        params.activation_height(NetworkUpgrade::Nu8).unwrap(),
    )
    .unwrap();
    let mut fields = V7Fields::default();
    fields.value_deltas.transparent = ZatBalance::from(pczt.fee().unwrap());
    fields.value_deltas.fee = -fields.value_deltas.transparent;
    let effects = TransactionData::<Effects>::from_parts_v7_with_pq(
        BranchId::Nu8,
        0,
        pczt.expiry_height(),
        pczt.transparent().extract_effects().unwrap(),
        None,
        None,
        None,
        fields,
        pczt.pq_transparent().extract_effects(),
    )
    .unwrap();
    let real = zcash_primitives::transaction::v7::PqTxOut::new(
        zcash_protocol::value::Zatoshis::from_u64(COIN_VALUE).unwrap(),
        transparent::pq::ParameterSet::Bonsai,
        w.commitment(0).unwrap(),
    );
    let digest = V7SignatureHashes::new(&effects, &[real])
        .unwrap()
        .pq_signature_hash(0)
        .unwrap();
    let mut checked = false;
    pczt.sign_bonsai(|request| {
        let verifies = |d: &[u8; 32]| {
            transparent::pq::bonsai::is_canonical(
                request.public_key(),
                d,
                request.signing_context(),
                &signatures[0].signature,
            )
        };
        assert!(verifies(request.digest()));
        assert!(!verifies(digest.as_ref()));
        checked = true;
        Ok::<_, PqError>(None)
    })
    .unwrap();
    assert!(checked);
}
