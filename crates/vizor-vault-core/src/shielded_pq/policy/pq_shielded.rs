//! Only this module can issue a payment approval. HWKS carries no input
//! selection, so the only admissible range covers all reconstructed notes.
use crate::shielded_pq::{KeySwitchError as Error, PaymentSummary, facts::PaymentFacts};
use std::{collections::BTreeSet, ops::Range};

pub(super) fn memo_text(bytes: &[u8]) -> Result<String, Error> {
    if bytes.is_empty() || !bytes.iter().all(|c| matches!(c, b'\n' | b' '..=b'~')) {
        return Err(Error::InvalidMemo);
    }
    String::from_utf8(bytes.to_vec()).map_err(|_| Error::InvalidMemo)
}

pub(in crate::shielded_pq) fn shape(
    nu9: bool,
    expiry: u32,
    tip: u32,
    count: usize,
) -> Result<(), Error> {
    if !nu9 || !(1..=3).contains(&count) {
        return Err(Error::InvalidShape);
    }
    if expiry <= tip || expiry >= 500_000_000 {
        return Err(Error::InvalidExpiry);
    }
    Ok(())
}

pub struct PaymentReview {
    summary: PaymentSummary,
    public: [u8; 36],
}

impl std::fmt::Debug for PaymentReview {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("PaymentReview").finish_non_exhaustive()
    }
}

pub struct ApprovedPqShieldedPayment(PaymentReview);

impl PaymentReview {
    pub fn summary(&self) -> &PaymentSummary {
        &self.summary
    }

    pub fn approve(
        self,
        displayed: &PaymentSummary,
        requested: Range<u16>,
    ) -> Result<ApprovedPqShieldedPayment, Error> {
        if &self.summary != displayed {
            return Err(Error::ReviewChanged);
        }
        if requested != (0..self.summary.total_inputs) {
            return Err(Error::InvalidInputRange);
        }
        Ok(ApprovedPqShieldedPayment(self))
    }
}

impl ApprovedPqShieldedPayment {
    pub(in crate::shielded_pq) fn statement(&self) -> (&PaymentSummary, &[u8; 36]) {
        (&self.0.summary, &self.0.public)
    }
}

pub(in crate::shielded_pq) fn review(f: PaymentFacts) -> Result<PaymentReview, Error> {
    let mut spent = BTreeSet::new();
    let mut input_value = 0;
    let mut amount = 0;
    let mut change = 0;
    let mut recipient = None;
    let mut memo = None;
    for (j, split) in f.splits.iter().enumerate() {
        // Each amount is money-range checked. At most 15 inputs and 15 outputs.
        let mut incoming = 0;
        let mut outgoing = 0;
        for (value, nf) in &split.inputs {
            if !spent.insert(*nf) {
                return Err(Error::DuplicateNullifier);
            }
            incoming += value;
        }
        for (i, output) in split.outputs.iter().enumerate() {
            if !output.random_encryption_matches {
                return Err(Error::HybridNotSupported);
            }
            if let Some(bytes) = &output.memo {
                if (j, i) != (0, 0) {
                    return Err(Error::InvalidMemo);
                }
                memo = Some(memo_text(bytes)?);
            }
            if i == 0 {
                let to = output.recipient.as_ref().ok_or(Error::OutputMismatch)?;
                if output.value == 0 || recipient.get_or_insert(to) != &to {
                    return Err(Error::OutputMismatch);
                }
                amount += output.value;
            } else {
                if output.recipient.is_some() || (output.value != 0 && !output.internal) {
                    return Err(Error::ExternalRecipient);
                }
                change += output.value;
            }
            outgoing += output.value;
        }
        if i128::from(incoming) - i128::from(outgoing) != i128::from(split.declared_balance) {
            return Err(Error::BalanceMismatch);
        }
        input_value += incoming;
    }
    if input_value.checked_sub(amount + change) != Some(f.fee)
        || i128::from(f.ironwood_delta) != i128::from(f.fee)
    {
        return Err(Error::BalanceMismatch);
    }
    if f.fee > f.rule_min_fee {
        return Err(Error::FeeExceedsMinimum);
    }
    Ok(PaymentReview {
        public: f.public,
        summary: PaymentSummary {
            network: f.network,
            account: f.account,
            expiry: f.expiry,
            joinsplits: f.splits.len(),
            total_inputs: u16::try_from(spent.len()).map_err(|_| Error::InvalidShape)?,
            input_value,
            recipient: recipient.ok_or(Error::InvalidShape)?.clone(),
            amount,
            memo,
            change,
            total_leaving_zat: amount + f.fee,
            fee: f.fee,
            request_id: f.request_id,
            sighash: f.sighash,
        },
    })
}
