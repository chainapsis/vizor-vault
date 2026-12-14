//! Exact independent review preimage. Streaming avoids retaining private bytes.
use super::*;
use minicbor::{Encoder, encode::Write};
use sha2::{Digest, Sha256};

struct HashWriter {
    hash: Sha256,
    length: usize,
    bound: usize,
}
impl Write for &mut HashWriter {
    type Error = ();
    fn write_all(&mut self, bytes: &[u8]) -> Result<(), Self::Error> {
        self.length = self
            .length
            .checked_add(bytes.len())
            .filter(|v| *v <= self.bound)
            .ok_or(())?;
        self.hash.update(bytes);
        Ok(())
    }
}

pub(super) fn independent_review_binding(
    request: &SigningRoundRequest,
    members: &[(u32, SigningMemberRef<'_>)],
    review: &SigningRoundReview,
    bound: usize,
) -> Result<SigningRoundReviewBinding, SigningRoundPrepareError> {
    let mut writer = HashWriter {
        hash: Sha256::new(),
        length: 0,
        bound,
    };
    writer
        .hash
        .update(vault_protocol::hash_domains::INDEPENDENT_REVIEW);
    encode_review(&mut Encoder::new(&mut writer), request, members, review)
        .map_err(|_| SigningRoundPrepareError::ResourceLimit)?;
    Ok(SigningRoundReviewBinding(writer.hash.finalize().into()))
}

fn encode_review<W: Write>(
    e: &mut Encoder<W>,
    request: &SigningRoundRequest,
    members: &[(u32, SigningMemberRef<'_>)],
    review: &SigningRoundReview,
) -> Result<(), minicbor::encode::Error<W::Error>> {
    e.array(4)?
        .bytes(request.round_digest().as_bytes())?
        .u8(match review.purpose() {
            SigningPurpose::Payment => 1,
            SigningPurpose::VotingDelegation => 2,
        })?
        .array(members.len() as u64)?;
    for ((ordinal, member), child) in members.iter().zip(request.children()) {
        let hash = match member {
            SigningMemberRef::Payment(m) => m.review_hash(),
            SigningMemberRef::VotingDelegation(m) => m.review_hash(),
        };
        e.array(4)?
            .u32(*ordinal)?
            .bytes(child.request().request_id.as_bytes())?
            .bytes(child.request().request_digest.as_bytes())?
            .bytes(hash.as_bytes())?;
    }
    if let Some(v) = &review.voting {
        e.array(8)?
            .bytes(&v.round_id)?
            .str(&v.round_name)?
            .u32(v.snapshot_height)?
            .str(&v.hotkey_address)?
            .bytes(&v.hotkey_receiver)?
            .u64(v.raw_amount_zat)?
            .u64(v.delegated_amount_zat)?
            .u64(v.ballot_count)?;
    } else {
        e.array(7)?
            .u64(review.fee_zat)?
            .bool(review.fee_above_standard)?
            .bool(review.change_index_unusual)?
            .u64(review.total_leaving_zat)?
            .array(review.pools.len() as u64)?;
        for p in &review.pools {
            let net_decimal = zeroize::Zeroizing::new(p.net_zat.to_string());
            e.array(5)?
                .u8(p.pool as u8)?
                .u64(p.input_zat)?
                .u64(p.owned_output_zat)?
                .u64(p.external_output_zat)?
                .str(net_decimal.as_str())?;
        }
        e.array(review.verified_intermediates.len() as u64)?;
        for i in &review.verified_intermediates {
            e.array(4)?
                .u32(i.parent_ordinal)?
                .u8(i.pool as u8)?
                .u32(i.action_index)?
                .u64(i.value_zat)?;
        }
        e.array(review.member_change_index_reviews.len() as u64)?;
        for m in &review.member_change_index_reviews {
            e.array(2)?.u32(m.ordinal)?.bool(m.unusual)?;
        }
    }
    Ok(())
}

#[cfg(test)]
pub(super) fn test_preimage(
    request: &SigningRoundRequest,
    members: &[(u32, SigningMemberRef<'_>)],
    review: &SigningRoundReview,
) -> Vec<u8> {
    let mut e = Encoder::new(Vec::new());
    encode_review(&mut e, request, members, review).unwrap();
    e.into_writer()
}
