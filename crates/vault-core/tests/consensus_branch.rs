use vault_core::{
    Error, NetworkId, SupportedConsensusBranch as Branch, spend_v2::SpendPolicyV2 as Policy,
};

#[test]
fn signing_branch_admission_is_closed_and_policies_remain_exact() {
    assert_eq!(Branch::try_from(0x37a5_165b).unwrap(), Branch::Nu6_3);
    assert_eq!(Branch::try_from(0x7719_0ad9).unwrap(), Branch::Nu7);
    for raw in [0, 1, u32::MAX, 0xc8e7_1055, 0xc2d6_d0b4] {
        assert!(matches!(
            Branch::try_from(raw),
            Err(Error::UnsupportedConsensusBranch)
        ));
    }
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        assert_eq!(
            Policy::provisional(network),
            Policy::provisional_exact(network, Branch::Nu6_3)
        );
        assert_ne!(
            Policy::provisional(network),
            Policy::provisional_exact(network, Branch::Nu7)
        );
    }
}

#[test]
fn nu7_expiry_rejects_only_the_statically_impossible_window() {
    for (network, activation) in [
        (NetworkId::Mainnet, 3_543_405),
        (NetworkId::Testnet, 4_465_026),
    ] {
        assert!(matches!(
            Branch::Nu7.validate_expiry(network, activation - 1),
            Err(Error::ConsensusBranchExpiry)
        ));
        Branch::Nu7.validate_expiry(network, activation).unwrap();
        Branch::Nu7
            .validate_expiry(network, activation + 1)
            .unwrap();
        // Zero is the consensus no-expiry sentinel, including governance.
        Branch::Nu7.validate_expiry(network, 0).unwrap();
        // Old snapshots and boundary requests remain supported after NU7.
        Branch::Nu6_3
            .validate_expiry(network, activation - 1)
            .unwrap();
        Branch::Nu6_3
            .validate_expiry(network, activation + 1)
            .unwrap();
    }
}

#[test]
fn supported_upgrade_metadata_comes_from_the_closed_core_authority() {
    assert_eq!(Branch::latest(), Branch::Nu7);
    assert_eq!(Branch::latest().display_name(), "NU7");
    assert_eq!(Branch::Nu6_3.display_name(), "NU6.3");
}
