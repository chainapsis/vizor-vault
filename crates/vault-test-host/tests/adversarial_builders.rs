use pczt::Pczt;
use vault_test_host::fixture::{
    FEE_VALUE, build_nonowned_change_fixture, build_nonowned_input_fixture,
    inject_dummy_spending_key, mutate_ironwood_value_sum, set_reserved_tx_modifiable_bit,
};

const FROZEN_SIGNER_VIEW: &[u8] =
    include_bytes!("../../../fixtures/ordinary-send/signer-view.pczt");

#[test]
fn semantic_adversarial_pczt_builders_remain_parseable() {
    for (magnitude, negative) in [(FEE_VALUE + 1, false), (FEE_VALUE, true)] {
        let bytes = mutate_ironwood_value_sum(FROZEN_SIGNER_VIEW, magnitude, negative).unwrap();
        assert_eq!(
            *Pczt::parse(&bytes).unwrap().ironwood().value_sum(),
            (magnitude, negative)
        );
    }
    Pczt::parse(&set_reserved_tx_modifiable_bit(FROZEN_SIGNER_VIEW).unwrap()).unwrap();

    let parsed = Pczt::parse(FROZEN_SIGNER_VIEW).unwrap();
    for index in 0..parsed.ironwood().actions().len() {
        let bytes = inject_dummy_spending_key(FROZEN_SIGNER_VIEW, index).unwrap();
        let reparsed = Pczt::parse(&bytes).unwrap();
        assert!(
            reparsed.ironwood().actions()[index]
                .spend()
                .dummy_sk()
                .is_some()
        );
    }

    Pczt::parse(&build_nonowned_change_fixture().unwrap().signer_pczt).unwrap();
    Pczt::parse(&build_nonowned_input_fixture().unwrap().signer_pczt).unwrap();
}
