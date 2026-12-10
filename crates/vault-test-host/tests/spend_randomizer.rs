//! Public synthetic PCZTs with a consistent randomized key, including alpha=0.

use std::sync::OnceLock;

use orchard::{
    keys::{SpendAuthorizingKey, SpendingKey},
    primitives::redpallas::{SpendAuth, SpendAuthRandomizer, VerificationKey},
};
use pczt::{Pczt, roles::verifier::Verifier};
use serde_json::json;
use vault_core::{
    SupportedConsensusBranch,
    spend::{SpendError, SpendPolicy, SpendScope},
};
use vault_protocol::{NetworkId, RequestId, SigningRequest};
use vault_protocol::{
    logical_manifest::{
        LogicalManifestChild, LogicalManifestRound, LogicalOperationId, LogicalSigningManifest,
    },
    signing_round::{SigningRoundRequest, SigningRoundRequestChild},
};
use vault_store::native_vault::VaultDraft;
use vault_test_host::fixture::{
    FixtureBuild, SYNTHETIC_VAULT_SEED, build_vault_fee_fixture_for_network, resign_dummy_action,
    signer_view_bytes,
};

fn fixture() -> &'static FixtureBuild {
    static FIXTURE: OnceLock<FixtureBuild> = OnceLock::new();
    FIXTURE.get_or_init(|| {
        build_vault_fee_fixture_for_network(
            NetworkId::Testnet,
            SupportedConsensusBranch::Nu6_3,
            20_000,
            0,
        )
        .unwrap()
    })
}

fn with_randomizer(dummy: bool, alpha: [u8; 32]) -> Pczt {
    let fixture = fixture();
    let original = Pczt::parse(&fixture.signer_pczt).unwrap();
    let real = fixture.expected_signing_actions[0].action_index as usize;
    let dummy_index = (0..original.ironwood().actions().len())
        .find(|i| *i != real)
        .unwrap();
    let index = if dummy { dummy_index } else { real };
    let sk = if dummy {
        SpendingKey::from_bytes(fixture.dummy_spending_key).unwrap()
    } else {
        SpendingKey::from_zip32_seed(&SYNTHETIC_VAULT_SEED, 1, zip32::AccountId::ZERO).unwrap()
    };
    let ask = SpendAuthorizingKey::from(&sk);
    let randomizer = SpendAuthRandomizer::from_bytes(alpha).unwrap();
    let rk = VerificationKey::<SpendAuth>::from(&ask.randomize(&randomizer));
    let rk: [u8; 32] = (&rk).into();
    let mut wire = serde_json::to_value(pczt::v2::Pczt::try_from(original).unwrap()).unwrap();
    wire["ironwood"]["actions"][index]["spend"]["alpha"] = json!(alpha);
    wire["ironwood"]["actions"][index]["spend"]["rk"] = json!(rk);
    let wire: pczt::v2::Pczt = serde_json::from_value(wire).unwrap();
    // rk is a transaction effect, so its change also needs a fresh valid dummy
    // preauthorization. The fixture's public dummy key is never a product key.
    Pczt::parse(
        &resign_dummy_action(&wire.serialize(), dummy_index, fixture.dummy_spending_key).unwrap(),
    )
    .unwrap()
}

fn validate(pczt: &Pczt) -> Result<vault_core::spend::ValidatedSpend, SpendError> {
    let mut public_words = [0; 24];
    public_words[23] = 102;
    let export = VaultDraft::restore_for_network(&public_words, NetworkId::Testnet)
        .unwrap()
        .complete_restore()
        .unwrap()
        .account_export()
        .unwrap();
    let request = SigningRequest::new(
        RequestId::new([0x76; 32]),
        NetworkId::Testnet,
        export.account_commitment,
        signer_view_bytes(&pczt.clone().serialize().unwrap()).unwrap(),
    )
    .unwrap();
    vault_core::signing_account::SigningAccountContext::from_account_export(&export)
        .unwrap()
        .validate_member(
            SpendPolicy::provisional(NetworkId::Testnet),
            &request,
            SpendScope::Single,
        )
}

#[test]
fn zero_real_spend_randomizer_is_refused_even_when_rk_matches() {
    let pczt = with_randomizer(false, [0; 32]);
    let fvk = orchard::keys::FullViewingKey::from(
        &SpendingKey::from_zip32_seed(&SYNTHETIC_VAULT_SEED, 1, zip32::AccountId::ZERO).unwrap(),
    );
    Verifier::new(pczt.clone())
        .with_ironwood::<(), _>(|bundle| {
            let real = fixture().expected_signing_actions[0].action_index as usize;
            bundle.actions()[real]
                .spend()
                .verify_rk(Some(&fvk))
                .unwrap();
            Ok(())
        })
        .unwrap();
    assert!(
        matches!(validate(&pczt), Err(SpendError::InvalidCommitment(reason)) if reason.contains("zero spend randomizer"))
    );
    let mut public_words = [0; 24];
    public_words[23] = 102;
    let material = VaultDraft::restore_for_network(&public_words, NetworkId::Testnet)
        .unwrap()
        .complete_restore()
        .unwrap();
    let export = material.account_export().unwrap();
    let identity = material.process_viewing_identity().unwrap();
    let request = SigningRequest::new(
        RequestId::new([0x77; 32]),
        NetworkId::Testnet,
        export.account_commitment,
        signer_view_bytes(&pczt.serialize().unwrap()).unwrap(),
    )
    .unwrap();
    let manifest = LogicalSigningManifest::new(
        LogicalOperationId::new([0x78; 32]),
        NetworkId::Testnet,
        export.account_commitment,
        vec![LogicalManifestChild::new(
            0,
            request.request_id,
            request.request_digest,
        )],
        vec![LogicalManifestRound::new(0, 0, 1)],
        vec![],
    )
    .unwrap();
    let round =
        SigningRoundRequest::round_zero(manifest, vec![SigningRoundRequestChild::new(0, request)])
            .unwrap();
    let result = identity.prepare_signing_round_zero(
        SpendPolicy::provisional(NetworkId::Testnet),
        round,
        vault_core::signing_round_verification::SigningRoundLimits::new(
            40, 5120, 96, 71680, 2787347, 40,
        )
        .unwrap(),
    );
    assert!(matches!(
        result,
        Err(vault_core::signing_round_verification::SigningRoundPrepareError::Binding)
    ));
}

#[test]
fn nonzero_real_spend_randomizer_still_validates() {
    let mut alpha = [0; 32];
    alpha[0] = 1;
    validate(&with_randomizer(false, alpha)).unwrap();
}

#[test]
fn zero_randomizer_on_preauthorized_dummy_does_not_reject_valid_padding() {
    let validated = validate(&with_randomizer(true, [0; 32])).unwrap();
    assert_eq!(validated.required_signatures().len(), 1);
}
