//! Public synthetic signing-round response shapes for cross-crate capacity tests.
//!
//! Available only with the existing test-authorization feature.

use vault_protocol::{
    AccountCommitment, ActionSignature, NetworkId, PoolId, RequestId, ReviewHash, SigningRequest,
    logical_manifest::LogicalOperationId,
    signing_round::{
        SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponse,
        SigningRoundResponseItem,
    },
};

const PUBLIC_SIGNER_PCZT: &[u8] = include_bytes!(
    "../../../fixtures/signing-round-v1/testnet/base-ordinary-ironwood/members/000-signer.pczt"
);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SigningRoundCapacityShape {
    LowIndices,
    HighIndices,
    WiderIndices,
    MaximumResponse,
}

pub struct SigningRoundCapacityFixture {
    pub request: SigningRoundRequest,
    pub response: SigningRoundResponse,
}

/// Builds forty distinct constructor-validated children with synthetic signatures.
pub fn signing_round_capacity_fixture(
    shape: SigningRoundCapacityShape,
) -> SigningRoundCapacityFixture {
    const MEMBERS: usize = 40;
    let signatures = match shape {
        SigningRoundCapacityShape::MaximumResponse => vault_protocol::signing_limits::SIGNATURES,
        _ => 96,
    };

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
    let request = SigningRoundRequest::new(
        LogicalOperationId::new([0x31; 32]),
        NetworkId::Testnet,
        account,
        children,
    )
    .expect("capacity round request");

    let items = requests
        .iter()
        .enumerate()
        .map(|(ordinal, _request)| {
            let count = signatures / MEMBERS + usize::from(ordinal < signatures % MEMBERS);
            let signatures = (0..count)
                .map(|local| {
                    let (pool, action_index) = match shape {
                        SigningRoundCapacityShape::MaximumResponse => {
                            // Spread each child's 47–48 signatures over two pools. Widen
                            // 22 indices in the first child to fill the 128 KiB envelope.
                            let wide = ordinal == 0 && local >= count - 22;
                            let pool = [PoolId::Transparent, PoolId::Orchard][local / 24];
                            (pool, local % 24 + if wide { 24 } else { 0 })
                        }
                        SigningRoundCapacityShape::LowIndices => (PoolId::Orchard, local),
                        SigningRoundCapacityShape::HighIndices => (PoolId::Orchard, 24 + local),
                        SigningRoundCapacityShape::WiderIndices => (
                            PoolId::Orchard,
                            usize::try_from(u32::MAX).expect("u32 action index")
                                - (count - local - 1),
                        ),
                    };
                    ActionSignature {
                        pool,
                        action_index: u32::try_from(action_index).expect("capacity action index"),
                        signature: [0x5a; 64],
                    }
                })
                .collect();
            SigningRoundResponseItem::new(signatures)
        })
        .collect();
    let response = SigningRoundResponse::new(&request, ReviewHash::new([0x71; 32]), items)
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
                .map(|child| child.signatures().len())
                .sum::<usize>(),
            96
        );
        let mut ids = fixture
            .request
            .children()
            .iter()
            .map(|child| *child.request().request_id.as_bytes())
            .collect::<Vec<_>>();
        ids.sort_unstable();
        ids.dedup();
        assert_eq!(ids.len(), 40);
    }
}
