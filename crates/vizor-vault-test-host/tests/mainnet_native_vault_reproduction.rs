use vizor_vault_protocol::NetworkId;

#[test]
fn checked_in_mainnet_receive_catalog_reproduces_from_bound_inputs() {
    let account = include_bytes!(concat!(
        "../../../fixtures/hash-domains-v1/native-vault-v2/mainnet/",
        "mainnet-account-export.pb"
    ));
    let review = include_bytes!(concat!(
        "../../../fixtures/hash-domains-v1/native-vault-v2/mainnet/",
        "mainnet-review.json"
    ));
    let generated = vizor_vault_test_host::receive_fixture::fixture_for_network(
        NetworkId::Mainnet,
        account,
        review,
    )
    .unwrap();
    let checked_in = include_bytes!(concat!(
        "../../../fixtures/hash-domains-v1/native-vault-v2/mainnet/",
        "mainnet-receive-addresses.json"
    ));

    assert_eq!(generated, checked_in);
}
