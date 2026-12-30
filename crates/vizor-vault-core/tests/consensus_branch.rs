use vizor_vault_core::{
    Error, NetworkId, SupportedConsensusBranch as Branch, TransactionBranch,
    spend::SpendPolicy as Policy,
};
use zcash_protocol::consensus::{Network, NetworkUpgrade, Parameters as _};

#[test]
fn signing_branch_admission_is_closed_and_policies_remain_exact() {
    assert_eq!(Branch::try_from(0x37a5_165b).unwrap(), Branch::Nu6_3);
    assert_eq!(Branch::try_from(0x7719_0ad9).unwrap(), Branch::Nu7);
    for raw in [
        0,
        1,
        u32::MAX,
        0xc8e7_1055,
        0xc2d6_d0b4,
        0x3d9f_4c20,
        0x3d9f_4c22,
    ] {
        assert!(matches!(
            TransactionBranch::try_from(raw),
            Err(Error::UnsupportedConsensusBranch)
        ));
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
fn transaction_branches_preserve_the_exact_signing_domain_and_rules() {
    for (raw, rules) in [
        (0x37a5_165b, Branch::Nu6_3),
        (0x7719_0ad9, Branch::Nu7),
        (0x42e1_3092, Branch::Nu8),
        (0x3d9f_4c21, Branch::Nu9),
    ] {
        let branch = TransactionBranch::try_from(raw).unwrap();
        assert_eq!(branch.rules(), rules);
        assert_eq!(branch.raw(), raw);
        assert_eq!(branch, TransactionBranch::from(rules));
        assert_eq!(
            Policy::provisional_exact(NetworkId::Mainnet, branch).consensus_branch,
            branch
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
    assert_eq!(Branch::latest(), Branch::Nu8);
    assert_eq!(Branch::latest().display_name(), "NU8");
    assert_eq!(Branch::Nu7.display_name(), "NU7");
    assert_eq!(Branch::Nu6_3.display_name(), "NU6.3");
}

#[test]
fn nu8_is_admitted_by_its_exact_branch_id() {
    assert_eq!(Branch::try_from(0x42e1_3092).unwrap(), Branch::Nu8);
    assert_eq!(u32::from(Branch::Nu8), 0x42e1_3092);
    assert_eq!(Branch::Nu8.display_name(), "NU8");
    for raw in [0x42e1_3091, 0x42e1_3093, 0xdead_beef] {
        assert!(matches!(
            Branch::try_from(raw),
            Err(Error::UnsupportedConsensusBranch)
        ));
    }
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        assert_ne!(
            Policy::provisional_exact(network, Branch::Nu8),
            Policy::provisional_exact(network, Branch::Nu7)
        );
    }
}

#[test]
fn nu8_expiry_is_bounded_by_its_floor_and_the_node_maximum() {
    // Each network's NU8 floor follows its activation schedule.
    for (network, nu7, floor) in [
        (NetworkId::Mainnet, 3_543_405, 3_685_000),
        (
            NetworkId::Testnet,
            4_465_026,
            u32::from(
                Network::TestNetwork
                    .activation_height(NetworkUpgrade::Nu8)
                    .unwrap(),
            ),
        ),
    ] {
        for expiry in [1, nu7, floor - 1] {
            if expiry >= floor {
                continue;
            }
            assert!(
                matches!(
                    Branch::Nu8.validate_expiry(network, expiry),
                    Err(Error::ConsensusBranchExpiry)
                ),
                "{network:?} expiry={expiry}"
            );
        }
        for expiry in [0, 500_000_000, u32::MAX] {
            assert!(
                matches!(
                    Branch::Nu8.validate_expiry(network, expiry),
                    Err(Error::ExpiryOutOfRange)
                ),
                "{network:?} expiry={expiry}"
            );
        }
        for expiry in [floor, floor + 1, floor + 170, 499_999_999] {
            Branch::Nu8.validate_expiry(network, expiry).unwrap();
        }
        // NU7 is unchanged: zero and every height from its activation up pass.
        Branch::Nu7.validate_expiry(network, 0).unwrap();
        assert!(matches!(
            Branch::Nu7.validate_expiry(network, nu7 - 1),
            Err(Error::ConsensusBranchExpiry)
        ));
        for expiry in [nu7, 499_999_999, 500_000_000, u32::MAX] {
            Branch::Nu7.validate_expiry(network, expiry).unwrap();
        }
    }
}

#[test]
fn nu9_is_recognized_but_unscheduled_on_both_public_networks() {
    assert_eq!(Branch::Nu9.display_name(), "NU9");
    assert_eq!(u32::from(Branch::Nu9), 0x3d9f_4c21);
    for (network, params) in [
        (NetworkId::Mainnet, Network::MainNetwork),
        (NetworkId::Testnet, Network::TestNetwork),
    ] {
        assert_eq!(params.activation_height(NetworkUpgrade::Nu9), None);
        for expiry in [0, 500_000_000, u32::MAX] {
            assert!(matches!(
                Branch::Nu9.validate_expiry(network, expiry),
                Err(Error::ExpiryOutOfRange)
            ));
        }
        for expiry in [1, 5_000_100, 499_999_999] {
            assert!(matches!(
                Branch::Nu9.validate_expiry(network, expiry),
                Err(Error::UnsupportedConsensusBranch)
            ));
        }
    }
}
