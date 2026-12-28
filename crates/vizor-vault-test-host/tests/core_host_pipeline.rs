use vizor_vault_test_host::{fixture::build_vault_fixture, signed_fixture::sign_vault_fixture};

#[test]
fn core_validates_signs_and_host_finalizes_synthetic_send() {
    let fixture = build_vault_fixture().unwrap();
    let signed = sign_vault_fixture(&fixture).unwrap();
    assert_eq!(signed.finalized.effect_hash, fixture.effect_hash);
    assert_eq!(signed.finalized.txid, fixture.effect_hash);
    assert_eq!(signed.response.signatures.len(), 1);
    assert_eq!(signed.review.fee_zat, 10_000);
}
