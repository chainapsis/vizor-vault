//! Public synthetic signing-round response shapes for cross-crate capacity tests.
//!
//! Available only with the existing test-authorization feature.

use vault_protocol::{
    AccountCommitment, ActionSignature, NetworkId, PoolId, RequestId, ReviewHash, SigningRequest,
    SigningResponse,
    logical_manifest::{LogicalManifestDigest, LogicalOperationId},
    signing_round::{
        AcceptedPrefixDigest, SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponse,
        SigningRoundResponseItem,
    },
};

const PUBLIC_SIGNER_PCZT: &[u8] = include_bytes!(
    "../tests/fixtures/signing-round-v1/testnet/base-ordinary-ironwood/members/000-signer.pczt"
);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SigningRoundCapacityShape {
    LowIndices,
    HighIndices,
    OneOver,
}

pub struct SigningRoundCapacityFixture {
    pub request: SigningRoundRequest,
    pub response: SigningRoundResponse,
}

/// Builds forty distinct constructor-validated children with 96 fixed signatures.
pub fn signing_round_capacity_fixture(
    shape: SigningRoundCapacityShape,
) -> SigningRoundCapacityFixture {
    const MEMBERS: usize = 40;
    const SIGNATURES: usize = 96;

    let account = AccountCommitment::new([0x22; 32]);
    let requests = (0..MEMBERS)
        .map(|ordinal| {
            let marker = u8::try_from(ordinal).expect("capacity ordinal") + 1;
            SigningRequest::new(
                RequestId::new([marker; 32]),
                NetworkId::Testnet,
                account,
                PUBLIC_SIGNER_PCZT.to_vec(),
            )
            .expect("public signer PCZT")
        })
        .collect::<Vec<_>>();
    let children = requests
        .iter()
        .enumerate()
        .map(|(ordinal, request)| {
            SigningRoundRequestChild::new(
                u32::try_from(ordinal).expect("capacity ordinal"),
                request.clone(),
            )
        })
        .collect();
    let request = SigningRoundRequest::later(
        LogicalOperationId::new([0x31; 32]),
        NetworkId::Testnet,
        account,
        LogicalManifestDigest::new([0x32; 32]),
        1,
        AcceptedPrefixDigest::new([0x33; 32]),
        children,
    )
    .expect("capacity round request");

    let mut signature_ordinal = 0usize;
    let items = requests
        .iter()
        .enumerate()
        .map(|(ordinal, request)| {
            let count = SIGNATURES / MEMBERS + usize::from(ordinal < SIGNATURES % MEMBERS);
            let signatures = (0..count)
                .map(|local| {
                    let action_index = match shape {
                        SigningRoundCapacityShape::LowIndices => local,
                        SigningRoundCapacityShape::HighIndices => 24 + local,
                        SigningRoundCapacityShape::OneOver if signature_ordinal < 51 => 256 + local,
                        SigningRoundCapacityShape::OneOver => 24 + local,
                    };
                    signature_ordinal += 1;
                    ActionSignature {
                        pool: PoolId::Orchard,
                        action_index: u32::try_from(action_index).expect("capacity action index"),
                        signature: [0x5a; 64],
                    }
                })
                .collect();
            let marker = u8::try_from(ordinal).expect("capacity ordinal") + 1;
            let response = SigningResponse::new(
                request.request_id,
                account,
                request.request_digest,
                ReviewHash::new([marker.wrapping_add(0x40); 32]),
                signatures,
            )
            .expect("capacity child response");
            SigningRoundResponseItem::new(
                u32::try_from(ordinal).expect("capacity ordinal"),
                response,
            )
        })
        .collect();
    let response = SigningRoundResponse::new(
        &request,
        ReviewHash::new([0x71; 32]),
        AcceptedPrefixDigest::new([0x72; 32]),
        items,
    )
    .expect("capacity round response");
    SigningRoundCapacityFixture { request, response }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn builder_uses_distinct_constructor_validated_children() {
        let fixture = signing_round_capacity_fixture(SigningRoundCapacityShape::LowIndices);
        assert_eq!(fixture.request.children().len(), 40);
        assert_eq!(fixture.response.children().len(), 40);
        assert_eq!(
            fixture
                .response
                .children()
                .iter()
                .map(|child| child.response().signatures.len())
                .sum::<usize>(),
            96
        );
        let mut ids = fixture
            .response
            .children()
            .iter()
            .map(|child| *child.response().request_id.as_bytes())
            .collect::<Vec<_>>();
        ids.sort_unstable();
        ids.dedup();
        assert_eq!(ids.len(), 40);
    }
}
