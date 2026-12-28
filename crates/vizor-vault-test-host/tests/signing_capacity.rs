//! Public synthetic measurements only. Stop at validation and projection.
//! No credential, signing, proof, fixture writer or alternate admission policy.
use pczt::roles::{creator::Creator, io_finalizer::IoFinalizer, updater::Updater};
use rand::{SeedableRng, rngs::StdRng};
use std::collections::BTreeSet;
use transparent::{
    address::TransparentAddress,
    bundle::{OutPoint, TxOut},
    keys::{AccountPubKey, NonHardenedChildIndex, TransparentKeyScope},
};
use vizor_vault_core::{
    round_validation::{self, ValidatedRound, recompute_candidate_review},
    signing_account::SigningAccountContext,
    signing_round_verification::{SigningRoundLimits, SigningRoundPrepareError},
    spend::SpendPolicy,
};
use vizor_vault_protocol::{
    Message, MessageKind, NetworkId, QrFrameEncoder, RequestId, SaplingProofKeyScope,
    SigningRequest,
    logical_manifest::LogicalOperationId,
    signing_round::{SigningRoundRequest, SigningRoundRequestChild},
};
use vizor_vault_test_host::{fixture, round_fixture};
use zcash_primitives::transaction::{
    builder::{BuildConfig, Builder, BundlePadding},
    fees::zip317::FeeRule,
};
use zcash_protocol::{consensus::TestNetwork, value::Zatoshis};

#[path = "../../test-support/current_account.rs"]
mod current_account;

const NETWORK: NetworkId = NetworkId::Testnet;
use vizor_vault_protocol::signing_limits::{self, ACCOUNTED_REVIEW_BYTES as REVIEW_BYTES};

fn account() -> SigningAccountContext {
    let bytes = current_account::encoded(include_bytes!(
        "../../../fixtures/sapling-viewing-account/testnet-account.pb"
    ));
    let Message::AccountExport(export) =
        Message::decode_for_kind(MessageKind::Account, &bytes).unwrap()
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

// These messages have one-byte field tags. The zero scalar is omitted,
// except inside a packed repeated field where its varint occupies one byte.
fn varint(n: usize) -> usize {
    n.max(1).ilog2() as usize / 7 + 1
}

fn field(len: usize) -> usize {
    1 + varint(len) + len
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
    // Protobuf request fields are the operation, network, account and
    // length-delimited children. Ordinal zero is omitted.
    let wire = 2 * field(32)
        + 2
        + sizes
            .iter()
            .enumerate()
            .map(|(i, &p)| field(2 * usize::from(i != 0) + 2 * field(32) + field(p)))
            .sum::<usize>();
    assert_eq!(body.len(), wire);
    let frames = [420, 882].map(|piece| {
        QrFrameEncoder::for_signing_round_request(&decoded, piece)
            .unwrap()
            .fragment_count()
    });
    assert_eq!(frames, [420, 882].map(|d| wire.div_ceil(d)));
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
    // Operation, network, account, request digest and aggregate review hash.
    let mut reply = 4 * field(32) + 2;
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
        // Packed pools and indices, then one signature per ordinary action.
        let pools = field(coords.len());
        let indices = field(coords.iter().map(|c| varint(c.action_index as usize)).sum());
        reply += field(pools + indices + coords.len() * field(64));
    }
    for scope in &scopes {
        let scope_bytes = 2 * usize::from(*scope == SaplingProofKeyScope::Internal);
        reply += field(scope_bytes + field(64));
    }
    let projection = prepared
        .response_projection(signing_limits::RESPONSE_FRAGMENT_BYTES)
        .unwrap();
    assert_eq!(projection.canonical_bytes(), reply);
    assert_eq!(
        projection.fragment_count(),
        reply.div_ceil(signing_limits::RESPONSE_FRAGMENT_BYTES)
    );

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
        "{name} compact={sizes:?} protobuf={wire} frames={frames:?} signatures={counts:?} scopes={} reply={reply} primary={} facts={facts} core_budget={lo} member_json={json:?}",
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
    let larger = measure("ordinary97", &account, &round(&account, children));
    assert_eq!(
        larger
            .members()
            .map(|(_, m)| m.required_signatures().len())
            .collect::<Vec<_>>(),
        [1, 1, 47, 48]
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
