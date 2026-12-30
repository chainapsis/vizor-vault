use super::*;
use vizor_vault_core::{RequestId, SigningRequest};
use vizor_vault_protocol::{
    Message, MessageKind,
    logical_manifest::LogicalOperationId,
    signing_round::{SigningRoundRequest, SigningRoundRequestChild},
};

#[test]
fn mainnet_voting_admission_uses_the_original_tx1_header_after_upgrades() {
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/governance-tx1-profile-v1");
    let Message::AccountExport(export) = Message::decode_for_kind(
        MessageKind::Account,
        &crate::current_account::encoded(&std::fs::read(root.join("account-export.pb")).unwrap()),
    )
    .unwrap() else {
        panic!("public synthetic Mainnet account export");
    };
    assert_eq!(export.network, NetworkId::Mainnet);
    for height in [
        3_543_404u32,
        3_543_405,
        3_543_406,
        3_684_999,
        3_685_000,
        3_685_001,
    ] {
        let mut id = [0x79; 32];
        id[..4].copy_from_slice(&height.to_le_bytes());
        let child = SigningRequest::new(
            RequestId::new(id),
            export.network,
            export.account_commitment,
            std::fs::read(root.join(height.to_string()).join("original.pczt")).unwrap(),
        )
        .unwrap();
        let request = SigningRoundRequest::new(
            LogicalOperationId::new(id),
            export.network,
            export.account_commitment,
            vec![SigningRoundRequestChild::new(0, child)],
        )
        .unwrap();
        let policy = RoundAdmission::Supported(NetworkId::Mainnet)
            .resolve(&request)
            .unwrap();
        assert_eq!(policy.network, NetworkId::Mainnet);
        assert_eq!(
            policy.consensus_branch,
            vizor_vault_core::SupportedConsensusBranch::Nu6_3.into(),
            "snapshot {height}"
        );
    }
}
