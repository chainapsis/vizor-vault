use super::*;
use vault_core::{RequestId, SigningRequest};
use vault_protocol::{
    Message, UrMessageType,
    logical_manifest::{
        LogicalManifestChild, LogicalManifestRound, LogicalOperationId, LogicalSigningManifest,
    },
    signing_round::{SigningRoundRequest, SigningRoundRequestChild},
};

#[test]
fn mainnet_voting_admission_uses_the_original_tx1_header_after_upgrades() {
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/governance-tx1-profile-v1");
    let Message::AccountExport(export) = Message::decode_for_ur_type(
        UrMessageType::Account.as_str(),
        &std::fs::read(root.join("account-export.cbor")).unwrap(),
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
        let manifest = LogicalSigningManifest::new(
            LogicalOperationId::new(id),
            export.network,
            export.account_commitment,
            vec![LogicalManifestChild::new(
                0,
                child.request_id,
                child.request_digest,
            )],
            vec![LogicalManifestRound::new(0, 0, 1)],
            vec![],
        )
        .unwrap();
        let request = SigningRoundRequest::round_zero(
            manifest,
            vec![SigningRoundRequestChild::new(0, child)],
        )
        .unwrap();
        let policy = RoundAdmission::Supported(NetworkId::Mainnet)
            .resolve(&request)
            .unwrap();
        assert_eq!(policy.network, NetworkId::Mainnet);
        assert_eq!(
            policy.consensus_branch,
            SupportedConsensusBranch::Nu6_3,
            "snapshot {height}"
        );
    }
}
