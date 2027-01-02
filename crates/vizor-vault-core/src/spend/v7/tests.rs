use super::*;
use crate::signing_account::SigningAccountContext;
use vizor_vault_protocol::{ActionSignature, SigningRequest};
use vizor_vault_test_host::pq_wallet::{EXPIRY_HEIGHT, Output, Payment, PqWallet, Receiver};

const NOTE: u64 = 2_000_000;
const PAID: u64 = 300_000;
const OWN: u64 = 200_000;
const FOREIGN: [u8; 32] = [5; 32];

fn wallet() -> PqWallet {
    PqWallet::public("").unwrap()
}

/// Ironwood funds of the account pay another wallet's Quantum-Safe address and the
/// account's own receiving key; the rest returns as Ironwood change.
fn payment(wallet: &PqWallet, own: Output) -> Payment {
    Payment {
        inputs: vec![],
        coins: vec![],
        outputs: vec![
            Output {
                to: Receiver::PqTransparent(FOREIGN),
                value: Some(PAID),
                origin: None,
            },
            own,
            Output {
                to: wallet.own_shielded(zip32::Scope::Internal, 0).unwrap(),
                value: None,
                origin: None,
            },
        ],
        paths: vec![],
        memo: vec![],
        note: Some(NOTE),
        expiry_height: EXPIRY_HEIGHT,
    }
}

fn own_output(wallet: &PqWallet) -> Output {
    Output {
        to: Receiver::PqTransparent(wallet.commitment(0).unwrap()),
        value: Some(OWN),
        origin: Some(wallet.origin(0).unwrap()),
    }
}

fn context(wallet: &PqWallet) -> SigningAccountContext {
    let export =
        vizor_vault_test_host::round_fixture::account_from_seed(NetworkId::Testnet, wallet.seed())
            .unwrap();
    SigningAccountContext::from_account_export(&export).unwrap()
}

fn request(context: &SigningAccountContext, pczt: Vec<u8>) -> SigningRequest {
    SigningRequest::new(
        RequestId::new([4; 32]),
        context.account_context().network(),
        context.account_context().account_commitment(),
        pczt,
    )
    .unwrap()
}

fn policy() -> SpendPolicy {
    SpendPolicy::provisional_exact(NetworkId::Testnet, crate::SupportedConsensusBranch::Nu8)
}

/// Signs every required action as the native signer does, from the seed.
fn sign(wallet: &PqWallet, validated: &ValidatedSpend) -> Vec<ActionSignature> {
    let signed = wallet.sign_own_ironwood(validated.pczt()).unwrap();
    validated
        .required_signatures()
        .iter()
        .map(|location| {
            let (_, signature) = signed
                .iter()
                .find(|(index, _)| *index == location.action_index)
                .unwrap();
            ActionSignature {
                pool: PoolId::Ironwood,
                action_index: location.action_index,
                signature: (*signature).into(),
            }
        })
        .collect()
}

fn response(validated: &ValidatedSpend, signatures: Vec<ActionSignature>) -> SigningResponse {
    SigningResponse::new(
        *validated.request_id(),
        validated.account_commitment(),
        *validated.request_digest(),
        *validated.review_hash(),
        signatures,
    )
    .unwrap()
}

#[test]
fn an_ironwood_payment_to_quantum_safe_addresses_is_reviewed_signed_and_verified() {
    let wallet = wallet();
    let unsigned = wallet
        .build_spending_own_note(&payment(&wallet, own_output(&wallet)))
        .unwrap();
    let context = context(&wallet);
    let bytes = unsigned.pczt.clone();
    assert_eq!(
        crate::bounded::inspect_purpose(&bytes, PROVISIONAL_MAX_SIGNER_PCZT_BYTES).unwrap(),
        crate::bounded::PcztPurpose::Payment
    );
    assert_eq!(
        crate::TransactionBranch::from_pczt(&bytes, PROVISIONAL_MAX_SIGNER_PCZT_BYTES).unwrap(),
        crate::TransactionBranch::from(crate::SupportedConsensusBranch::Nu8)
    );
    let validated = context
        .validate_member(policy(), &request(&context, bytes), SpendScope::Single)
        .unwrap();
    let review = validated.review();
    assert!(validated.is_v7());
    assert_eq!(review.transaction_version, V7_TX_VERSION);
    assert_eq!(review.fee_zat, unsigned.fee);
    assert_eq!(review.conventional_fee_zat, 5_000);
    assert!(review.fee_above_standard());

    let quantum_safe: Vec<_> = review
        .outputs
        .iter()
        .filter(|output| output.receiver_kind == ReceiverKind::QuantumSafe)
        .collect();
    assert_eq!(quantum_safe.len(), 2);
    assert_eq!(quantum_safe[0].role, OutputRole::ExternalPayment);
    assert_eq!(quantum_safe[0].receiver, FOREIGN);
    assert_eq!(quantum_safe[0].amount_zat, PAID);
    assert_eq!(quantum_safe[1].role, OutputRole::ClaimedOwnPayment);
    assert_eq!(quantum_safe[1].receiver, wallet.commitment(0).unwrap());
    assert!(quantum_safe.iter().all(|output| {
        output.pool == ReviewPool::Transparent
            && output.address_kind == AddressKind::QuantumSafe
            && output.memo.is_none()
    }));
    let change = NOTE - PAID - OWN - unsigned.fee;
    assert!(review.outputs.iter().any(|output| {
        output.pool == ReviewPool::Ironwood
            && output.role == OutputRole::OwnedInternal
            && output.amount_zat == change
    }));
    // A claimed own key cannot be proven before signing, so it counts as leaving.
    assert_eq!(review.external_debit_zat, PAID + OWN + unsigned.fee);
    assert_eq!(validated.pq_own_key_claims().len(), 1);
    assert_eq!(review.required_signatures.len(), 1);
    assert_eq!(review.required_signatures[0].pool, ReviewPool::Ironwood);

    let signatures = sign(&wallet, &validated);
    verify_spend_response(&validated, &response(&validated, signatures.clone())).unwrap();
    let mut forged = signatures;
    forged[0].signature[0] ^= 1;
    assert!(verify_spend_response(&validated, &response(&validated, forged)).is_err());

    // Revalidation of the retained bytes reproduces the approved review.
    let hash = *validated.review_hash();
    assert_eq!(*validated.revalidate_exact().unwrap().review_hash(), hash);
}

fn parse(bytes: &[u8]) -> V3Pczt {
    V3Pczt::parse_on_device(bytes, zcash_protocol::consensus::NetworkType::Test).unwrap()
}

/// Replaces the one field with these bytes.
fn replaced(pczt: &[u8], field: &[u8], with: &[u8]) -> Vec<u8> {
    let at = pczt
        .windows(field.len())
        .position(|bytes| bytes == field)
        .unwrap();
    [&pczt[..at], with, &pczt[at + field.len()..]].concat()
}

#[test]
fn swapped_ironwood_output_amounts_are_rejected_even_when_the_total_is_unchanged() {
    let wallet = wallet();
    let context = context(&wallet);
    let payment = payment(
        &wallet,
        Output {
            to: wallet.own_shielded(zip32::Scope::External, 1).unwrap(),
            value: Some(OWN),
            origin: None,
        },
    );
    let unsigned = wallet.build_spending_own_note(&payment).unwrap();
    let validate =
        |bytes| context.validate_member(policy(), &request(&context, bytes), SpendScope::Single);
    validate(unsigned.pczt.clone()).unwrap();

    // Locate each amount by its recipient, independent of action order.
    let bundle = parse(&unsigned.pczt).ironwood_bundle().unwrap().unwrap();
    let [first, second] = bundle.actions().as_slice() else {
        panic!("expected two Ironwood actions");
    };
    let a = first.output().value().unwrap().inner();
    let b = second.output().value().unwrap().inner();
    assert_ne!(a, b);
    let mut swapped = unsigned.pczt;
    for (action, from, to) in [(first, a, b), (second, b, a)] {
        let recipient = action.output().recipient().unwrap().to_raw_address_bytes();
        let field = |amount| {
            let mut bytes = recipient.to_vec();
            bytes.extend(postcard::to_allocvec(&Some(amount)).unwrap());
            bytes
        };
        swapped = replaced(&swapped, &field(from), &field(to));
    }
    assert_eq!(validate(swapped).err(), Some(invalid("action 0: cv_net")));
}

#[test]
fn a_request_without_the_viewing_key_has_the_same_review() {
    let wallet = wallet();
    let context = context(&wallet);
    let unsigned = wallet
        .build_spending_own_note(&payment(&wallet, own_output(&wallet)))
        .unwrap();
    let stated = unsigned.finalize(&unsigned.draft).unwrap();
    let omitted = wallet.without_viewing_key(&stated).unwrap();
    // Neither the key nor its parts nk and rivk are left.
    let key = wallet.orchard_viewing_key().unwrap();
    for part in [&key[32..64], &key[64..]] {
        assert!(stated.windows(32).any(|bytes| bytes == part));
        assert!(!omitted.windows(32).any(|bytes| bytes == part));
    }
    assert_eq!(stated.len() - omitted.len(), key.len());

    let review = |pczt: Vec<u8>| {
        context
            .validate_member(policy(), &request(&context, pczt), SpendScope::Single)
            .unwrap()
            .review()
            .clone()
    };
    let (mut stated, omitted) = (review(stated), review(omitted));
    assert_ne!(stated.request_digest, omitted.request_digest);
    stated.request_digest = omitted.request_digest;
    stated.resource_usage = omitted.resource_usage.clone();
    assert_eq!(stated, omitted);
}

#[test]
fn a_request_without_the_viewing_key_is_bound_to_the_selected_account() {
    let wallet = wallet();
    let context = context(&wallet);
    let unsigned = wallet
        .build_spending_own_note(&payment(&wallet, own_output(&wallet)))
        .unwrap();
    let refusal = |context: &SigningAccountContext, pczt: Vec<u8>| {
        context
            .validate_member(policy(), &request(context, pczt), SpendScope::Single)
            .err()
    };
    let other = PqWallet::public("other").unwrap();
    assert_eq!(
        refusal(&self::context(&other), unsigned.pczt.clone()),
        Some(SpendError::AccountMismatch)
    );
    // A stated key of another account is never replaced by the selected one.
    let stated = unsigned.finalize(&unsigned.draft).unwrap();
    assert!(
        refusal(
            &context,
            replaced(
                &stated,
                &wallet.orchard_viewing_key().unwrap(),
                &other.orchard_viewing_key().unwrap(),
            ),
        )
        .is_some()
    );

    let bundle = parse(&unsigned.pczt).ironwood_bundle().unwrap().unwrap();
    let spend = |signed: bool| {
        bundle
            .actions()
            .iter()
            .map(|action| action.spend())
            .find(|spend| spend.spend_auth_sig().is_some() == signed)
            .unwrap()
    };
    // The note, its nullifier and the randomized key must be the account's.
    let own = spend(false);
    for (name, field) in [
        ("rho", own.rho().unwrap().to_bytes()),
        ("rseed", *own.rseed().unwrap().as_bytes()),
        ("alpha", own.alpha().unwrap().to_bytes()),
    ] {
        let mut other = [0; 32];
        other[0] = 2;
        let refused = refusal(&context, replaced(&unsigned.pczt, &field, &other));
        assert!(
            matches!(&refused, Some(SpendError::InvalidCommitment(error)) if error.contains("InvalidIronwood")),
            "{name}: {refused:?}"
        );
    }

    // Padding is checked with its own key: it cannot leave the key out, and it is
    // not the account's to sign.
    let padding = spend(true);
    let key = padding.fvk().as_ref().unwrap().to_bytes();
    let signature: [u8; 64] = padding.spend_auth_sig().as_ref().unwrap().into();
    assert!(
        refusal(
            &context,
            replaced(&unsigned.pczt, &[&[1][..], &key].concat(), &[0]),
        )
        .is_some()
    );
    assert_eq!(
        refusal(
            &context,
            replaced(&unsigned.pczt, &[&[1][..], &signature].concat(), &[0]),
        ),
        Some(SpendError::AccountMismatch)
    );
}

#[test]
fn a_false_own_quantum_safe_claim_reviews_but_fails_the_seed_proof() {
    let wallet = wallet();
    let other = PqWallet::public("other").unwrap();
    let mut origin = wallet.origin(0).unwrap();
    origin.public_key = other.origin(0).unwrap().public_key;
    let false_claim = Output {
        to: Receiver::PqTransparent(other.commitment(0).unwrap()),
        value: Some(OWN),
        origin: Some(origin),
    };
    let unsigned = wallet
        .build_spending_own_note(&payment(&wallet, false_claim))
        .unwrap();
    let context = context(&wallet);
    let validated = context
        .validate_member(
            policy(),
            &request(&context, unsigned.pczt),
            SpendScope::Single,
        )
        .unwrap();
    let claims = validated.pq_own_key_claims();
    assert_eq!(claims.len(), 1);
    let account = PqAccount::from_context(
        context.account_context(),
        context.transparent_context().seed_fingerprint(),
    );
    assert_eq!(
        bonsai::prove_own_keys(wallet.seed(), &account, claims),
        Err(PqError::NotOwned)
    );

    // The true claim proves.
    let unsigned = wallet
        .build_spending_own_note(&payment(&wallet, own_output(&wallet)))
        .unwrap();
    let validated = context
        .validate_member(
            policy(),
            &request(&context, unsigned.pczt),
            SpendScope::Single,
        )
        .unwrap();
    bonsai::prove_own_keys(wallet.seed(), &account, validated.pq_own_key_claims()).unwrap();
}

#[test]
fn v3_branch_discovery_enforces_the_byte_limit_and_rejects_unknown_ids() {
    let wallet = wallet();
    let bytes = wallet
        .build_spending_own_note(&payment(&wallet, own_output(&wallet)))
        .unwrap()
        .pczt;
    assert!(matches!(
        crate::TransactionBranch::from_pczt(&bytes, bytes.len() - 1),
        Err(crate::Error::PcztTooLarge)
    ));
    let unknown = replaced(
        &bytes,
        &postcard::to_allocvec(&0x42e1_3092u32).unwrap(),
        &postcard::to_allocvec(&0x3d9f_4c22u32).unwrap(),
    );
    assert!(matches!(
        crate::TransactionBranch::from_pczt(&unknown, unknown.len()),
        Err(crate::Error::UnsupportedConsensusBranch)
    ));
}

#[derive(Clone)]
struct ScheduledNu9(NetworkId);

impl Parameters for ScheduledNu9 {
    fn network_type(&self) -> zcash_protocol::consensus::NetworkType {
        network_params(self.0).network_type()
    }

    fn activation_height(
        &self,
        upgrade: zcash_protocol::consensus::NetworkUpgrade,
    ) -> Option<BlockHeight> {
        match upgrade {
            zcash_protocol::consensus::NetworkUpgrade::Nu9 => Some(EXPIRY_HEIGHT.into()),
            _ => network_params(self.0).activation_height(upgrade),
        }
    }
}

#[test]
fn nu9_zip333_requires_a_schedule_and_commits_to_the_exact_branch() {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        check_nu9_schedule(network);
    }
}

fn check_nu9_schedule(network: NetworkId) {
    use crate::SupportedConsensusBranch::{Nu8, Nu9};
    use zakura_pq_keys::{
        PqKeyIndex, PqKeyOrigin, PqKeyPolicy, PqKeyScope, PqSignRequest, PqSigner as _,
        SeedPqSigner,
    };
    let params = ScheduledNu9(network);
    let w = PqWallet::public_on(network, "").unwrap();
    let export =
        vizor_vault_test_host::round_fixture::account_from_seed(network, w.seed()).unwrap();
    let c = SigningAccountContext::from_account_export(&export).unwrap();
    let previous = SpendPolicy::provisional_exact(network, Nu8);
    let nu8 = w.build(&w.payment().unwrap()).unwrap().pczt;
    let bytes = replaced(
        &nu8,
        &postcard::to_allocvec(&0x42e1_3092u32).unwrap(),
        &postcard::to_allocvec(&0x3d9f_4c21u32).unwrap(),
    );
    let branch = crate::TransactionBranch::from_pczt(&bytes, bytes.len()).unwrap();
    assert_eq!(branch.rules(), Nu9);
    let p = SpendPolicy::provisional_exact(network, branch);
    let req = request(&c, bytes.clone());
    for policy in [previous, p] {
        assert_eq!(
            c.validate_member(policy, &req, SpendScope::Single).err(),
            Some(SpendError::UnsupportedConsensusBranch)
        );
    }
    let scheduled = |req: &SigningRequest| {
        analyze_with_params(
            p,
            req,
            c.account_context(),
            c.transparent_context(),
            SpendScope::Single,
            &params,
        )
    };
    for (expiry, error) in [
        (0, SpendError::ExpiryOutOfRange),
        (EXPIRY_HEIGHT - 1, SpendError::ConsensusBranchExpiry),
        (500_000_000, SpendError::ExpiryOutOfRange),
    ] {
        let invalid = replaced(
            &bytes,
            &postcard::to_allocvec(&EXPIRY_HEIGHT).unwrap(),
            &postcard::to_allocvec(&expiry).unwrap(),
        );
        assert_eq!(scheduled(&request(&c, invalid)).err(), Some(error));
    }
    assert!(Nu9.v7_target(&params, 499_999_999).is_ok());
    let mut current = scheduled(&req).unwrap();
    let mut prior = analyze(
        previous,
        &request(&c, nu8),
        c.account_context(),
        c.transparent_context(),
        SpendScope::Single,
    )
    .unwrap();
    assert_eq!(current.review.consensus_branch_id, 0x3d9f_4c21);
    assert_ne!(current.review.effect_hash, prior.review.effect_hash);
    let rows = &current.review.quantum_safe_inputs;
    let old_rows = &prior.review.quantum_safe_inputs;
    assert_ne!(rows[0].digest, old_rows[0].digest);

    // Sign the public fixture with the wallet library and verify against both domains.
    let seed = secrecy::SecretVec::new(w.seed().to_vec());
    let mut signer = SeedPqSigner::new(&seed, &params, EXPIRY_HEIGHT.into()).unwrap();
    let mut signatures = vec![];
    current
        .pczt
        .sign_bonsai(|input| {
            let signed = signer
                .sign(&[PqSignRequest {
                    origin: PqKeyOrigin {
                        network: params.network_type(),
                        account: zip32::AccountId::ZERO,
                        policy: PqKeyPolicy::first_slice(),
                        scope: PqKeyScope::External,
                        index: PqKeyIndex::new(0).unwrap(),
                    },
                    message: input.digest().to_vec(),
                    ctx: input.signing_context().to_vec(),
                }])
                .unwrap();
            signatures.push(ActionSignature {
                pool: PoolId::QuantumSafe,
                action_index: 0,
                signature: signed[0].0.clone().into(),
            });
            Ok::<_, PqError>(None)
        })
        .unwrap();
    bonsai::round::verify(&mut current.pczt, rows, &signatures).unwrap();
    assert_eq!(
        bonsai::round::verify(&mut prior.pczt, old_rows, &signatures),
        Err(PqError::Signing)
    );
}

#[test]
fn a_version_7_member_is_refused_before_nu8() {
    let wallet = wallet();
    let context = context(&wallet);
    let unsigned = wallet
        .build_spending_own_note(&payment(&wallet, own_output(&wallet)))
        .unwrap();
    let nu7 =
        SpendPolicy::provisional_exact(NetworkId::Testnet, crate::SupportedConsensusBranch::Nu7);
    assert_eq!(
        context
            .validate_member(nu7, &request(&context, unsigned.pczt), SpendScope::Single)
            .err(),
        Some(SpendError::UnsupportedShape("version 7 payment before NU8"))
    );
}
