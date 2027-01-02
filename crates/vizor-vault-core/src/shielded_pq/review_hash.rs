//! Canonical proto2 review preimages. Only an immutable rebuilt review exposes a hash.
use super::{KeySwitchError, KeySwitchReview, PaymentReview};
use vizor_vault_protocol::{
    Error, ReviewHash, hash_domains,
    protobuf::{self, Writer},
};

fn recipient(
    w: &mut Writer<'_>,
    address: &str,
    amount: u64,
    memo: Option<&str>,
) -> Result<(), Error> {
    w.bytes(1, address.as_bytes())?;
    w.uint(2, amount)?;
    if let Some(text) = memo {
        w.bytes(3, text.as_bytes())?;
    }
    Ok(())
}

fn hash(
    domain: &[u8],
    emit: impl Fn(&mut Writer<'_>) -> Result<(), Error>,
) -> Result<ReviewHash, KeySwitchError> {
    protobuf::sha256(domain, super::MAX_REQUEST_BYTES, emit)
        .map(ReviewHash::new)
        .map_err(|_| KeySwitchError::TooLarge)
}

impl KeySwitchReview {
    pub fn review_hash(&self) -> Result<ReviewHash, KeySwitchError> {
        hash(hash_domains::KEY_SWITCH_REVIEW, |w| self.write(w))
    }

    fn write(&self, w: &mut Writer<'_>) -> Result<(), Error> {
        let s = self.summary();
        w.nested(1, |w| {
            w.bytes(1, &s.request_id)?;
            w.bytes(2, &s.sighash)?;
            w.uint(3, s.network as u64)?;
            w.uint(4, s.account.into())?;
            w.uint(5, s.expiry.into())?;
            w.uint(6, s.joinsplits as u64)?;
            w.uint(7, s.input_value)?;
            w.uint(8, s.fee)?;
            w.uint(9, s.total_leaving_zat)
        })?;
        w.uint(2, s.self_upgrade_only.into())?;
        w.uint(3, s.moved_to_new_keys_zat)?;
        for o in &s.external_outputs {
            w.nested(4, |w| {
                recipient(w, &o.address, o.amount_zat, o.memo.as_deref())
            })?;
        }
        w.uint(5, s.orchard_spends as u64)?;
        w.uint(6, s.rule_min_fee)?;
        w.uint(7, s.orchard_released_zat)
    }
}

impl PaymentReview {
    pub fn review_hash(&self) -> Result<ReviewHash, KeySwitchError> {
        hash(hash_domains::PQ_SHIELDED_REVIEW, |w| self.write(w))
    }

    fn write(&self, w: &mut Writer<'_>) -> Result<(), Error> {
        let s = self.summary();
        w.nested(1, |w| {
            w.bytes(1, &s.request_id)?;
            w.bytes(2, &s.sighash)?;
            w.uint(3, s.network as u64)?;
            w.uint(4, s.account.into())?;
            w.uint(5, s.expiry.into())?;
            w.uint(6, s.joinsplits as u64)?;
            w.uint(7, s.input_value)?;
            w.uint(8, s.fee)?;
            w.uint(9, s.total_leaving_zat)
        })?;
        w.uint(2, s.total_inputs.into())?;
        w.nested(3, |w| {
            recipient(w, &s.recipient, s.amount, s.memo.as_deref())
        })?;
        w.uint(4, s.change)?;
        if s.hybrid_encrypted {
            w.uint(5, 1)?;
        }
        w.uint(6, s.rule_min_fee)?;
        for amount in &s.split_amounts_zat {
            w.uint(7, *amount)?;
        }
        Ok(())
    }
}

/// A single HWKS transaction has one summary and one independent purpose.
pub enum ReviewedRequest {
    KeySwitch(KeySwitchReview),
    PqShielded(PaymentReview),
}

impl ReviewedRequest {
    /// The same member protobuf used by the independent review binding.
    pub fn canonical_review_bytes(&self) -> Result<zeroize::Zeroizing<Vec<u8>>, KeySwitchError> {
        protobuf::encode(super::MAX_REQUEST_BYTES, |w| match self {
            Self::KeySwitch(review) => review.write(w),
            Self::PqShielded(review) => review.write(w),
        })
        .map_err(|_| KeySwitchError::TooLarge)
    }

    pub(super) fn binding(
        &self,
        request: &vizor_vault_protocol::signing_round::SigningRoundRequest,
    ) -> Result<ReviewHash, KeySwitchError> {
        let (purpose, member) = match self {
            Self::KeySwitch(review) => (3, review.review_hash()?),
            Self::PqShielded(review) => (4, review.review_hash()?),
        };
        let child = &request.children()[0];
        hash(hash_domains::INDEPENDENT_REVIEW, |w| {
            w.bytes(1, request.round_digest().as_bytes())?;
            w.uint(2, purpose)?;
            w.nested(3, |w| {
                w.uint(1, child.ordinal().into())?;
                w.bytes(2, child.request().request_id.as_bytes())?;
                w.bytes(3, child.request().request_digest.as_bytes())?;
                w.bytes(4, member.as_bytes())
            })?;
            match self {
                Self::KeySwitch(review) => w.nested(6, |w| review.write(w)),
                Self::PqShielded(review) => w.nested(7, |w| review.write(w)),
            }
        })
    }
}
