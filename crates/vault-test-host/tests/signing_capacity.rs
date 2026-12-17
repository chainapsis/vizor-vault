//! Public synthetic measurements only. Stop at validation and projection.
//! No credential, signing, proof, fixture writer or alternate admission policy.
use pczt::roles::{creator::Creator, io_finalizer::IoFinalizer, updater::Updater};
use rand::{SeedableRng, rngs::StdRng};
use std::{collections::BTreeSet, convert::Infallible};
use transparent::{
    address::{Script, TransparentAddress},
    bundle::{OutPoint, TxIn, TxOut},
    keys::{AccountPubKey, NonHardenedChildIndex, TransparentKeyScope},
};
use vault_core::bonsai::{PqAccount, PqError, PqSpend};
use vault_core::{
    round_validation::{self, ValidatedRound, recompute_candidate_review},
    signing_account::SigningAccountContext,
    signing_round_verification::{SigningRoundLimits, SigningRoundPrepareError},
    spend::SpendPolicy,
};
use vault_protocol::{
    Message, NetworkId, RequestId, SaplingProofKeyScope, SigningRequest, UrFragmentEncoder,
    UrMessageType,
    logical_manifest::LogicalOperationId,
    pq_transparent::{
        MAX_PQ_FUNDING_TRANSACTIONS, MAX_PQ_INPUTS, PQ_SIGNATURE_BYTES, PqInputSignature,
        PqTransparentRequest, PqTransparentResponse,
    },
    signing_round::{SigningRoundRequest, SigningRoundRequestChild},
};
use vault_test_host::{fixture, round_fixture};
use zcash_primitives::transaction::{
    Authorized, Transaction, TransactionData,
    builder::{BuildConfig, Builder, BundlePadding},
    fees::zip317::FeeRule,
    v7::{PqParts, PqTxOut, pq_outpoint},
};
use zcash_protocol::{
    consensus::{BranchId, TestNetwork},
    value::Zatoshis,
};

#[path = "../../test-support/current_account.rs"]
mod current_account;
#[path = "../../test-support/domain_capture.rs"]
mod domain_capture;

const NETWORK: NetworkId = NetworkId::Testnet;
use vault_protocol::signing_limits::{self, ACCOUNTED_REVIEW_BYTES as REVIEW_BYTES};

fn account() -> SigningAccountContext {
    let bytes = current_account::encoded(include_bytes!(
        "../../../fixtures/sapling-viewing-account/testnet-account.cbor"
    ));
    let Message::AccountExport(export) =
        Message::decode_for_ur_type(UrMessageType::Account.as_str(), &bytes).unwrap()
    else {
        panic!("expected public account")
    };
    SigningAccountContext::from_account_export(&export).unwrap()
}

fn config() -> BuildConfig {
    BuildConfig::Standard {
        sapling_anchor: None,
        orchard_anchor: None,
        ironwood_anchor: None,
        orchard_padding: BundlePadding::DEFAULT,
        ironwood_padding: BundlePadding::DEFAULT,
    }
}

fn limits(bytes: usize) -> SigningRoundLimits {
    SigningRoundLimits::new(
        signing_limits::MEMBERS,
        signing_limits::FACTS,
        signing_limits::SIGNATURES,
        bytes,
        signing_limits::MEMBERS,
    )
    .unwrap()
}

fn round(
    account: &SigningAccountContext,
    compact: impl IntoIterator<Item = Vec<u8>>,
) -> SigningRoundRequest {
    let commitment = account.account_export().account_commitment;
    let children = compact
        .into_iter()
        .enumerate()
        .map(|(i, pczt)| {
            let request =
                SigningRequest::new(RequestId::new([i as u8 + 1; 32]), NETWORK, commitment, pczt)
                    .unwrap();
            SigningRoundRequestChild::new(i as u32, request)
        })
        .collect();
    SigningRoundRequest::new(
        LogicalOperationId::new([0x61; 32]),
        NETWORK,
        commitment,
        children,
    )
    .unwrap()
}

// Canonical CBOR integer, length and count widths for these bounded samples.
fn width(n: usize) -> usize {
    match n {
        0..=23 => 1,
        24..=255 => 2,
        256..=65535 => 3,
        _ => 5,
    }
}

fn measure(
    name: &str,
    account: &SigningAccountContext,
    request: &SigningRoundRequest,
) -> ValidatedRound {
    let body = request.encode_sensitive().unwrap();
    let decoded = SigningRoundRequest::decode(&body).unwrap();
    assert!(decoded == *request);
    let sizes: Vec<_> = decoded
        .children()
        .iter()
        .map(|c| c.request().pczt().len())
        .collect();
    let expected = 74
        + width(sizes.len())
        + sizes
            .iter()
            .enumerate()
            .map(|(i, &p)| 73 + width(i) + width(p) + p)
            .sum::<usize>();
    assert_eq!(body.len(), expected);
    let frames = [300, 600].map(|piece| {
        UrFragmentEncoder::for_signing_round_request(&decoded, piece)
            .unwrap()
            .fragment_count()
    });
    assert_eq!(frames, [300, 600].map(|d| body.len().div_ceil(d)));
    let prepared = round_validation::prepare(
        account,
        SpendPolicy::provisional(NETWORK),
        decoded,
        limits(REVIEW_BYTES),
    )
    .unwrap();
    let mut scopes = BTreeSet::new();
    let mut outpoints = BTreeSet::new();
    let mut facts = 0;
    let mut json = Vec::new();
    let mut counts = Vec::new();
    let mut reply = 144 + width(sizes.len());
    for (_, member) in prepared.members() {
        let spend = member.as_payment().unwrap();
        let f = spend.verified_facts();
        facts += f.transparent_inputs().len()
            + f.transparent_outputs().len()
            + f.shielded_inputs().len()
            + f.shielded_outputs().len();
        for input in f.transparent_inputs() {
            assert!(outpoints.insert((input.prevout_txid, input.prevout_index)));
        }
        let bytes =
            round_fixture::review_json(spend.review(), member.review_hash().as_bytes()).unwrap();
        json.push(bytes.len());
        scopes.extend(member.sapling_scopes().unwrap());
        let coords = member.required_signatures();
        counts.push(coords.len());
        reply += width(coords.len())
            + coords
                .iter()
                .map(|c| 68 + width(c.action_index as usize))
                .sum::<usize>();
    }
    if !scopes.is_empty() {
        reply += 2 + 68 * scopes.len();
    }
    let projection = prepared.response_projection(600).unwrap();
    assert_eq!(projection.canonical_bytes(), reply);
    assert_eq!(projection.fragment_count(), reply.div_ceil(600));

    // Find the smallest accepted accounting budget over the same verified members.
    // This is not a process memory measurement or the complete native review DTO.
    let members: Vec<_> = prepared.members().collect();
    let check = |bytes| recompute_candidate_review(request, &members, &limits(bytes));
    let (mut lo, mut hi) = (1, REVIEW_BYTES);
    while lo < hi {
        let mid = lo + (hi - lo) / 2;
        match check(mid) {
            Ok(_) => hi = mid,
            Err(SigningRoundPrepareError::ResourceLimit) => lo = mid + 1,
            Err(_) => panic!("unexpected review error"),
        }
    }
    assert!(&check(lo).unwrap() == prepared.review());
    assert!(matches!(
        check(lo - 1),
        Err(SigningRoundPrepareError::ResourceLimit)
    ));
    println!(
        "{name} compact={sizes:?} request={} frames={frames:?} signatures={counts:?} scopes={} reply={reply} primary={} facts={facts} core_budget={lo} member_json={json:?}",
        body.len(),
        scopes.len(),
        projection.fragment_count()
    );
    prepared
}

// Build transparent-only Compact children from a captured public viewing account.
// Every input has a distinct synthetic prevout and a real BIP44 public derivation.
fn transparent(account: &SigningAccountContext, tag: u8, count: usize) -> Vec<u8> {
    let public =
        AccountPubKey::deserialize(&account.account_context().transparent_account_pubkey())
            .unwrap()
            .derive_address_pubkey(TransparentKeyScope::EXTERNAL, NonHardenedChildIndex::ZERO)
            .unwrap();
    let address = TransparentAddress::from_pubkey(&public);
    let height = fixture::synthetic_nu6_3_target_height(NETWORK).unwrap();
    let mut builder = Builder::new(TestNetwork, height.into(), config());
    let recipient = TransparentAddress::PublicKeyHash([0x31; 20]);
    for index in 0..count {
        builder
            .add_transparent_p2pkh_input(
                public,
                OutPoint::new([tag; 32], index as u32),
                TxOut::new(Zatoshis::const_from_u64(100_000), address.script().into()),
            )
            .unwrap();
    }
    let rule = FeeRule::standard();
    let amount = 100_000 * count as u64 - builder.get_fee(&rule).unwrap().into_u64();
    builder
        .add_transparent_output(&recipient, Zatoshis::from_u64(amount).unwrap())
        .unwrap();
    let parts = builder
        .build_for_pczt(StdRng::from_seed([tag; 32]), &rule)
        .unwrap()
        .pczt_parts;
    let created = Creator::build_from_parts(parts).unwrap();
    let updated = Updater::new(created)
        .update_transparent_with(|mut bundle| {
            bundle.update_output_with(0, |mut output| {
                output.set_user_address(
                    zcash_keys::address::Address::Transparent(recipient).encode(&TestNetwork),
                );
                Ok(())
            })?;
            for i in 0..count {
                let path = vec![0x8000_002c, 0x8000_0001, 0x8000_0000, 0, 0];
                let derivation = transparent::pczt::Bip32Derivation::parse(
                    *account.account_export().seed_fingerprint.as_bytes(),
                    path,
                )
                .unwrap();
                bundle.update_input_with(i, |mut input| {
                    input.set_bip32_derivation(public.serialize(), derivation);
                    Ok(())
                })?;
            }
            Ok(())
        })
        .unwrap()
        .finish();
    let original = IoFinalizer::new(updated).finalize_io().unwrap();
    fixture::signer_view_bytes(&original.serialize().unwrap()).unwrap()
}

#[test]
fn compact_96_and_97() {
    let account = account();
    for (name,original) in [
        ("self",include_bytes!("../../../fixtures/native-producer-roundtrip/testnet-self-payment/original.pczt").as_slice()),
        ("maximum_no_change",include_bytes!("../../../fixtures/native-producer-roundtrip/testnet-maximum-no-change/original.pczt").as_slice()),
    ] {
        measure(name,&account,&round(&account,[fixture::signer_view_bytes(original).unwrap()]));
    }
    let mut children = [
        include_bytes!("../../../fixtures/sapling-owned-migration/testnet-external/signer.pczt")
            .to_vec(),
        include_bytes!("../../../fixtures/sapling-owned-migration/testnet-internal/signer.pczt")
            .to_vec(),
        transparent(&account, 0x51, 47),
        transparent(&account, 0x52, 47),
    ];
    let accepted = measure("ordinary96", &account, &round(&account, children.clone()));
    assert_eq!(
        accepted
            .members()
            .map(|(_, m)| m.required_signatures().len())
            .collect::<Vec<_>>(),
        [1, 1, 47, 47]
    );
    assert_eq!(
        accepted
            .members()
            .flat_map(|(_, m)| m.sapling_scopes().unwrap())
            .collect::<BTreeSet<_>>(),
        BTreeSet::from([
            SaplingProofKeyScope::External,
            SaplingProofKeyScope::Internal
        ])
    );
    children[3] = transparent(&account, 0x52, 48);
    let over = round(&account, children);
    let policy = SpendPolicy::provisional(NETWORK);
    let last = account
        .validate_member(
            policy,
            over.children()[3].request(),
            vault_core::spend::SpendScope::Single,
        )
        .unwrap();
    assert_eq!(last.required_signatures().len(), 48);
    assert!(matches!(
        round_validation::prepare(&account, policy, over.clone(), limits(REVIEW_BYTES)),
        Err(SigningRoundPrepareError::ResourceLimit)
    ));
    println!(
        "ordinary97 request={} product=ResourceLimit",
        over.encode_sensitive().unwrap().len()
    );
}

#[test]
fn linked_compact_controls() {
    let account = account();
    let pair = round_fixture::differing_flags_request();
    let parent = round(&account, [pair.children()[0].request().pczt().to_vec()]);
    let alone = measure("parent", &account, &parent);
    assert!(alone.review().change_index_unusual());
    assert!(alone.review().verified_intermediates().is_empty());
    for (name, request, parents) in [
        ("linked", pair, vec![0]),
        ("two_edges", round_fixture::two_edge_request(), vec![0, 2]),
    ] {
        let validated = measure(name, &account, &request);
        let review = validated.review();
        assert!(!review.change_index_unusual());
        assert_eq!(
            review
                .verified_intermediates()
                .iter()
                .map(|e| e.parent_ordinal())
                .collect::<Vec<_>>(),
            parents
        );
        for edge in review.verified_intermediates() {
            assert_eq!(edge.value_zat(), 110_000);
            let i = edge.parent_ordinal() as usize;
            let parent = validated.members().nth(i).unwrap().1.as_payment().unwrap();
            let child = validated
                .members()
                .nth(i + 1)
                .unwrap()
                .1
                .as_payment()
                .unwrap();
            assert!(parent.review().change_index_unusual);
            let input = &child.verified_facts().transparent_inputs()[0];
            assert!(&input.prevout_txid == parent.effect_hash());
            assert_eq!(input.prevout_index, edge.action_index());
        }
    }
}

// Keep the public v7 parent layout, with synthetic independent prevouts and
// stripped authorizations. Only the spending PCZT's fee is under test.
fn parent(template: &Transaction, index: usize, outputs: Vec<PqTxOut>) -> Transaction {
    let mut legacy = template.transparent_bundle().unwrap().clone();
    assert_eq!(legacy.vin.len(), 1);
    legacy.vin[0] = TxIn::from_parts(
        OutPoint::new([0x73; 32], index as u32),
        Script::default(),
        legacy.vin[0].sequence(),
    );
    TransactionData::<Authorized>::from_parts_v7_with_pq(
        BranchId::Nu8,
        template.lock_time(),
        template.expiry_height(),
        Some(legacy),
        None,
        None,
        None,
        template.v7_fields().unwrap().clone(),
        Some(PqParts::from_parts(vec![], outputs)),
    )
    .unwrap()
    .freeze()
    .unwrap()
}

fn pq_spend(source: &pczt::v3::Pczt, parents: &[Transaction]) -> pczt::v3::Pczt {
    let target = fixture::standard_nu8_activation_height(NETWORK)
        .unwrap()
        .into();
    let input = &source.pq_transparent().inputs()[0];
    let key = input.single_key_public_key().unwrap();
    let origin = input.key_origins().get(key).unwrap();
    let build = |amount| {
        let mut builder =
            Builder::new(TestNetwork, target, config()).with_expiry_height(source.expiry_height());
        for tx in parents {
            let before = tx.transparent_bundle().unwrap().vout.len();
            for (i, coin) in tx.pq_parts().unwrap().outputs().iter().enumerate() {
                builder
                    .add_transparent_pq_input_external::<Infallible>(
                        key,
                        pq_outpoint(tx.txid(), before, i).unwrap(),
                        *coin,
                    )
                    .unwrap();
            }
        }
        builder
            .add_transparent_output(
                &TransparentAddress::PublicKeyHash([0x32; 20]),
                Zatoshis::from_u64(amount).unwrap(),
            )
            .unwrap();
        builder
    };
    let total: u64 = parents
        .iter()
        .flat_map(|tx| tx.pq_parts().unwrap().outputs())
        .map(|c| c.value().into_u64())
        .sum();
    let rule = FeeRule::standard();
    let fee = build(1).get_fee(&rule).unwrap().into_u64();
    let mut parts = build(total - fee)
        .build_for_pczt(StdRng::from_seed([0x54; 32]), &rule)
        .unwrap()
        .pczt_parts;
    for input in parts.pq_transparent.as_mut().unwrap().inputs_mut() {
        input.set_key_origin(key, origin.clone()).unwrap();
    }
    let unsigned = pczt::v3::Pczt::from_parts(parts, target).unwrap();
    let bytes = unsigned.serialize();
    let parsed = pczt::v3::Pczt::parse(&bytes, &TestNetwork, target).unwrap();
    assert!(parsed.serialize() == bytes);
    assert_eq!(parsed.fee().unwrap().into_u64(), fee);
    parsed.verify_spent_coins(parents).unwrap();
    parsed
}

fn measure_pq(
    account: PqAccount,
    pczt: &pczt::v3::Pczt,
    parents: &[Transaction],
    n: usize,
) -> usize {
    let mut funding = Vec::new();
    for tx in parents {
        let mut raw = vec![];
        tx.write(&mut raw).unwrap();
        let (id, stripped) = vault_test_host::pq_wallet::without_signatures(&raw).unwrap();
        assert!(id == *tx.txid().as_ref() && stripped == raw);
        assert!(raw.len() <= 57_344);
        funding.push(raw);
    }
    let inputs = pczt.pq_transparent().inputs();
    assert_eq!(inputs.len(), n);
    let mut outpoints = BTreeSet::new();
    let mut sources = Vec::new();
    for input in inputs {
        assert!(outpoints.insert((*input.prevout_txid(), input.prevout_index())));
        if !sources.contains(input.prevout_txid()) {
            sources.push(*input.prevout_txid());
        }
    }
    assert!(parents.iter().map(Transaction::txid).eq(sources));
    let bytes = pczt.serialize();
    assert!(bytes.len() <= 8192);
    let p = bytes.len();
    let f = funding.len();
    let parent_bytes: usize = funding.iter().map(Vec::len).sum();
    let size = 75
        + width(f)
        + width(p)
        + p
        + parent_bytes
        + funding.iter().map(|v| width(v.len())).sum::<usize>();
    let frames = [300, 600].map(|d| size.div_ceil(d));
    let reply = 73 + 7817 * n;
    let id = RequestId::new([n as u8; 32]);
    let refs: Vec<_> = funding.iter().map(Vec::as_slice).collect();
    let request = |parents: &[&[u8]]| {
        PqTransparentRequest::new(id, NETWORK, account.commitment, &bytes, parents)
    };
    let result = request(&refs);
    let status = if f > MAX_PQ_FUNDING_TRANSACTIONS {
        assert!(matches!(result, Err(vault_protocol::Error::ResourceLimit)));
        "ResourceLimit"
    } else {
        let body = result.unwrap().encode().unwrap();
        assert_eq!(body.len(), size);
        let decoded = PqTransparentRequest::decode(&body).unwrap();
        assert!(decoded.encode().unwrap().as_slice() == body.as_slice());
        let review = vault_core::bonsai::review(account, &decoded);
        if n > MAX_PQ_INPUTS {
            assert!(matches!(review, Err(PqError::InputCount)));
            "InputCount"
        } else {
            let review = review.unwrap();
            assert_eq!(review.spend(), PqSpend::PqCoins { inputs: n });
            assert_eq!(review.fee(), pczt.fee().unwrap().into_u64());
            assert!(!review.fee_above_standard());
            assert_eq!(review.expiry_height(), u32::from(pczt.expiry_height()));
            if f > 1 {
                let mut wrong = refs.clone();
                wrong.swap(0, 1);
                assert!(matches!(
                    vault_core::bonsai::review(account, &request(&wrong).unwrap()),
                    Err(PqError::Funding)
                ));
            }
            assert_eq!(
                [300, 600].map(
                    |d| UrFragmentEncoder::for_pq_transparent_request(&decoded, d)
                        .unwrap()
                        .fragment_count()
                ),
                frames
            );
            let signatures = (0..n)
                .map(|i| PqInputSignature::new(i as u32, &[0; PQ_SIGNATURE_BYTES]).unwrap())
                .collect();
            let response = PqTransparentResponse::new(&decoded, signatures).unwrap();
            response.verify_binding(&decoded).unwrap();
            assert_eq!(response.encode().unwrap().len(), reply);
            assert_eq!(
                UrFragmentEncoder::for_pq_transparent_response(&response, 600)
                    .unwrap()
                    .fragment_count(),
                reply.div_ceil(600)
            );
            "reviewed"
        }
    };
    println!(
        "pq inputs={n} parents={f} pczt={p} parent_bytes={parent_bytes} request_size={size} frames={frames:?} reply_size={reply} primary={} product={status}",
        reply.div_ceil(600)
    );
    size
}

#[test]
fn pq_shared_and_distinct() {
    let context = account();
    let account = PqAccount {
        account_index: context.account_context().account_index(),
        network: NETWORK,
        commitment: context.account_export().account_commitment,
        seed_fingerprint: *context.account_export().seed_fingerprint.as_bytes(),
        transparent_account: context.account_context().transparent_account_pubkey(),
        orchard_viewing_key: context.account_context().orchard_fvk_bytes(),
    };
    let request = PqTransparentRequest::decode(include_bytes!(
        "../../../fixtures/hash-domains-v1/adapter-contracts/pq-inputs/send.request.cbor"
    ))
    .unwrap();
    vault_core::bonsai::review(account, &request).unwrap();
    let target = fixture::standard_nu8_activation_height(NETWORK)
        .unwrap()
        .into();
    let source = pczt::v3::Pczt::parse(request.pczt(), &TestNetwork, target).unwrap();
    let coin = *source.pq_transparent().inputs()[0].coin();
    let template = Transaction::read(request.funding().next().unwrap(), BranchId::Nu8).unwrap();
    assert_eq!(MAX_PQ_INPUTS, 16);
    assert_eq!(MAX_PQ_FUNDING_TRANSACTIONS, 16);
    for n in 1..=17 {
        let shared = [parent(&template, 0, vec![coin; n])];
        let shared_size = measure_pq(account, &pq_spend(&source, &shared), &shared, n);
        if n > 1 {
            let distinct: Vec<_> = (0..n).map(|i| parent(&template, i, vec![coin])).collect();
            let distinct_size = measure_pq(account, &pq_spend(&source, &distinct), &distinct, n);
            assert!(shared_size < distinct_size);
        }
    }
}
