//! Current single-member round adapter for public synthetic host fixtures.
#[path = "../../test-support/linked_parent.rs"]
pub mod linked_parent;
use anyhow::Result;
use vault_core::signing_round_verification::SigningRoundLimits;
use vault_protocol::SigningRequest;
use vault_protocol::logical_manifest::LogicalOperationId;
use vault_protocol::signing_round::{SigningRoundRequest, SigningRoundRequestChild};

#[path = "../../vault-protocol/tests/support/retained_round_facts.rs"]
mod retained_round_facts;

/// The approved schedules share one frozen public account. Resolve its
/// current commitment from the same pinned corpus as the retained requests.
pub fn approved_schedule_account(source: &[u8]) -> Result<Vec<u8>> {
    anyhow::ensure!(
        source
            == include_bytes!(
                "../../../fixtures/approved-schedule-producer/direct-canonical/account-export.cbor"
            ),
        "unexpected retained schedule account"
    );
    Ok(crate::current_account::encoded(source))
}

/// Extracts public PCZT facts from the retained synthetic corpus into a new
/// independent request. The production decoder never admits the former header,
/// and this helper does not reuse its aggregate review or response binding.
pub fn retained_public_request(bytes: &[u8]) -> SigningRoundRequest {
    use sha2::{Digest as _, Sha256};
    retained_round_facts::request(bytes, Sha256::digest(bytes).into())
}

/// The public transparent-only Internal/1001 producer pinned by the independent
/// core golden. Its raw flag is true while the linked terminal flag is false.
pub fn differing_flags_request() -> SigningRoundRequest {
    let vector: serde_json::Value = serde_json::from_str(include_str!(
        "../../../fixtures/hash-domains-v1/independent-request-differing-flags.json"
    ))
    .expect("public independent vector");
    SigningRoundRequest::decode(
        &hex::decode(vector["request"].as_str().expect("public request hex"))
            .expect("public request bytes"),
    )
    .expect("current independent request")
}

/// Builds two disjoint, actually linked public transaction pairs. Only the
/// second funding outpoint and its child's reference change; all ownership
/// derivations, values and scripts stay real producer facts. The signer must
/// derive both edges from the resulting PCZTs without a declared graph.
pub fn two_edge_request() -> SigningRoundRequest {
    use vault_protocol::{RequestId, SigningRequest};
    let source = differing_flags_request();
    let parent = source.children()[0].request();
    let child = source.children()[1].request();
    let parsed = pczt::Pczt::parse(parent.pczt()).expect("public funding PCZT");
    assert_eq!(parsed.transparent().inputs().len(), 1);
    let first_outpoint = *parsed.transparent().inputs()[0].prevout_txid();
    let mut second_outpoint = first_outpoint;
    second_outpoint[0] ^= 1;
    let second_parent = replace_public_outpoint(parent.pczt(), first_outpoint, second_outpoint);
    let parsed = pczt::Pczt::parse(&second_parent).expect("second funding PCZT");
    assert_eq!(
        *parsed.transparent().inputs()[0].prevout_txid(),
        second_outpoint
    );
    let effect = crate::fixture::effect_hash(&second_parent).expect("public funding effects");
    let parsed_child = pczt::Pczt::parse(child.pczt()).expect("public child PCZT");
    assert_eq!(parsed_child.transparent().inputs().len(), 1);
    let second_child = replace_public_outpoint(
        child.pczt(),
        *parsed_child.transparent().inputs()[0].prevout_txid(),
        effect,
    );
    let children = [
        parent.pczt().to_vec(),
        child.pczt().to_vec(),
        second_parent,
        second_child,
    ]
    .into_iter()
    .enumerate()
    .map(|(ordinal, pczt)| {
        SigningRoundRequestChild::new(
            ordinal as u32,
            SigningRequest::new(
                RequestId::new([ordinal as u8 + 0xb0; 32]),
                source.network(),
                source.account_commitment(),
                pczt,
            )
            .expect("public two-edge child"),
        )
    })
    .collect();
    SigningRoundRequest::new(
        LogicalOperationId::new([0xb4; 32]),
        source.network(),
        source.account_commitment(),
        children,
    )
    .expect("public two-edge request")
}

fn replace_public_outpoint(bytes: &[u8], previous: [u8; 32], replacement: [u8; 32]) -> Vec<u8> {
    // This is a closed synthetic fixture edit, never a runtime PCZT codec.
    // Require the full typed previous outpoint to occur exactly once so no
    // unrelated bytes or hidden serializer layout assumptions can be edited.
    let matches = bytes
        .windows(32)
        .enumerate()
        .filter_map(|(index, window)| (window == previous).then_some(index))
        .collect::<Vec<_>>();
    let [index] = matches.as_slice() else {
        panic!("unique public outpoint field")
    };
    let mut changed = bytes.to_vec();
    changed[*index..*index + 32].copy_from_slice(&replacement);
    assert_ne!(changed, bytes);
    assert!(pczt::Pczt::parse(&changed).is_ok());
    changed
}

/// Encodes raw current envelopes, including malformed optional information,
/// without normalizing them through the product encoder before QR ingestion.
pub fn information_variant_frames(request: &SigningRoundRequest, malformed: bool) -> Vec<String> {
    let mut bytes = request.encode().expect("public independent envelope");
    assert_eq!(bytes[0], 0xa4);
    bytes[0] = 0xa5;
    // Key 21 is information-only. Nonminimal integer zero must still be refused
    // before an otherwise identical request can take the replay shortcut.
    bytes.extend_from_slice(if malformed {
        &[0x15, 0x18, 0x00]
    } else {
        &[0x15, 0x82, 0x01, 0x61, b'x']
    });
    if malformed {
        assert!(SigningRoundRequest::decode(&bytes).is_err());
    } else {
        assert_eq!(SigningRoundRequest::decode(&bytes).unwrap(), *request);
        assert_ne!(bytes, request.encode().unwrap());
    }
    let mut encoder = ur::Encoder::new(
        &bytes,
        200,
        vault_protocol::UrMessageType::RoundRequest.as_str(),
    )
    .expect("public raw information frames");
    assert!(
        encoder.fragment_count() <= vault_protocol::MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS as usize
    );
    (0..encoder.fragment_count())
        .map(|_| encoder.next_part().expect("public raw frame"))
        .collect()
}

pub fn single_request(request: SigningRequest) -> Result<SigningRoundRequest> {
    Ok(SigningRoundRequest::new(
        LogicalOperationId::new(*request.request_digest.as_bytes()),
        request.network,
        request.account_commitment,
        vec![SigningRoundRequestChild::new(0, request)],
    )?)
}

pub fn limits() -> SigningRoundLimits {
    SigningRoundLimits::new(40, 4096, 96, 8 * 1024 * 1024, 40).expect("nonzero fixture limits")
}

/// Derives the single current O+S+T profile for documented public fixture material.
pub fn account_from_seed(
    network: vault_protocol::NetworkId,
    seed: &[u8],
) -> Result<vault_protocol::AccountExport> {
    let params = match network {
        vault_protocol::NetworkId::Mainnet => zcash_protocol::consensus::Network::MainNetwork,
        vault_protocol::NetworkId::Testnet => zcash_protocol::consensus::Network::TestNetwork,
    };
    let canonical = crate::fixture::canonical_vault_ufvk(&params, seed, zip32::AccountId::ZERO)?;
    Ok(vault_protocol::AccountExport::new(
        network,
        0,
        vault_protocol::SeedFingerprint::new(
            zip32::fingerprint::SeedFingerprint::from_seed(seed)
                .ok_or_else(|| anyhow::anyhow!("public fixture seed length"))?
                .to_bytes(),
        ),
        canonical,
    )?)
}

/// Encodes the exact current native payment review for public fixture producers.
pub fn review_json(review: &vault_core::spend::SpendReview, hash: &[u8; 32]) -> Result<Vec<u8>> {
    crate::spend_review::encode(review, hash)
}
