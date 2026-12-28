//! A payment round's review shows each pool's totals and the fee summed over its members.
//! Each member's own amounts are within MAX_MONEY; their sums must be too, as the voting
//! round already requires of its totals, because every platform refuses to show more.
use vizor_vault_core::{
    signing_account::SigningAccountContext,
    signing_round_verification::{SigningRoundPrepareError, prepare_request},
    spend::SpendPolicy,
};
use vizor_vault_protocol::{
    NetworkId, RequestId, SigningRequest,
    logical_manifest::LogicalOperationId,
    signing_round::{SigningRoundRequest, SigningRoundRequestChild},
};
use vizor_vault_test_host::{
    fixture::{SYNTHETIC_VAULT_SEED, build_independent_batch_item_with_input_for_seed_and_network},
    round_fixture::{account_from_seed, limits},
};

const MAX_MONEY: u64 = 21_000_000 * 100_000_000;

/// Prepares one round of two payments, each spending one note of the given value.
fn prepare(inputs: [u64; 2]) -> Result<(), SigningRoundPrepareError> {
    let network = NetworkId::Testnet;
    let export = account_from_seed(network, &SYNTHETIC_VAULT_SEED).unwrap();
    let context = SigningAccountContext::from_account_export(&export).unwrap();
    let children: Vec<_> = inputs
        .into_iter()
        .enumerate()
        .map(|(ordinal, value)| {
            let fixture = build_independent_batch_item_with_input_for_seed_and_network(
                &SYNTHETIC_VAULT_SEED,
                ordinal,
                network,
                value,
            )
            .unwrap();
            SigningRequest::new(
                RequestId::new([0x70 + u8::try_from(ordinal).unwrap(); 32]),
                network,
                export.account_commitment,
                fixture.signer_pczt,
            )
            .unwrap()
        })
        .collect();

    let request = SigningRoundRequest::new(
        LogicalOperationId::new([0x71; 32]),
        network,
        export.account_commitment,
        children
            .into_iter()
            .zip(0..)
            .map(|(child, index)| SigningRoundRequestChild::new(index, child))
            .collect(),
    )
    .unwrap();
    prepare_request(
        &context,
        SpendPolicy::provisional(network),
        request,
        limits(),
    )
    .map(|_| ())
}

#[test]
fn a_round_whose_payments_together_pass_max_money_is_refused() {
    // Each payment is within MAX_MONEY, but together they spend one zatoshi too many each.
    assert_eq!(
        prepare([MAX_MONEY / 2 + 1, MAX_MONEY / 2 + 1]).err(),
        Some(SigningRoundPrepareError::Arithmetic)
    );
    // Exactly MAX_MONEY in all is shown.
    assert_eq!(prepare([MAX_MONEY / 2, MAX_MONEY / 2]).err(), None);
}
