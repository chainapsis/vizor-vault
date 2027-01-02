//! Only this module can issue a payment approval. HWKS carries no input
//! selection, so the only admissible range covers all reconstructed notes.
use super::{
    KeySwitchError as Error, PaymentSummary,
    facts::{PaymentFacts, Split},
};
use std::ops::Range;

pub(super) fn memo_text(bytes: &[u8]) -> Result<String, Error> {
    if bytes.is_empty() || !bytes.iter().all(|c| matches!(c, b'\n' | b' '..=b'~')) {
        return Err(Error::InvalidMemo);
    }
    String::from_utf8(bytes.to_vec()).map_err(|_| Error::InvalidMemo)
}

pub(super) fn shape(nu9: bool, expiry: u32, tip: u32, count: usize) -> Result<(), Error> {
    match count {
        0 => return Err(Error::InvalidShape),
        1..=3 => {}
        _ => return Err(Error::TooLarge),
    }
    super::validate_header(nu9, expiry, tip)
}

pub struct PaymentReview {
    summary: PaymentSummary,
    funded_notes: usize,
    public: [u8; 36],
}

impl std::fmt::Debug for PaymentReview {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("PaymentReview").finish_non_exhaustive()
    }
}

pub struct ApprovedPqShieldedPayment(PaymentReview);

impl PaymentReview {
    /// Display count from the reconstructed inputs, excluding zero-value padding.
    pub fn funded_notes(&self) -> usize {
        self.funded_notes
    }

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
    pub(super) fn statement(&self) -> (&PaymentSummary, &[u8; 36]) {
        (&self.0.summary, &self.0.public)
    }
}

pub(super) fn review(f: PaymentFacts) -> Result<PaymentReview, Error> {
    let mut total_inputs = 0;
    let mut funded_notes = 0;
    let mut input_value = 0;
    let mut amount = 0;
    let mut split_amounts_zat = Vec::new();
    let mut change = 0;
    let mut recipient = None;
    let mut memo = None;
    for (j, split) in f.splits.iter().enumerate() {
        // Each amount is money-range checked. At most 15 inputs and 15 outputs.
        total_inputs += split.inputs.len();
        for (value, _) in &split.inputs {
            funded_notes += usize::from(*value > 0);
            input_value += value;
        }
        for (i, output) in split.outputs.iter().enumerate() {
            if let Some(bytes) = &output.memo {
                if (j, i) != (0, 0) {
                    return Err(Error::InvalidMemo);
                }
                memo = Some(memo_text(bytes)?);
            }
            if i == 0 {
                let to = output.recipient.as_ref().ok_or(Error::OutputMismatch)?;
                if output.value == 0 {
                    return Err(Error::OutputMismatch);
                }
                let (first, hybrid) = *recipient.get_or_insert((to, output.hybrid));
                if first != to {
                    return Err(Error::ExternalRecipient);
                }
                if hybrid != output.hybrid {
                    return Err(Error::OutputMismatch);
                }
                amount += output.value;
                if f.splits.len() > 1 {
                    split_amounts_zat.push(output.value);
                }
            } else {
                if output.recipient.is_some() {
                    return Err(Error::ExternalRecipient);
                }
                if !output.is_padding && recipient.is_none_or(|(_, hybrid)| hybrid != output.hybrid)
                {
                    return Err(Error::OutputMismatch);
                }
                change += output.value;
            }
        }
    }
    if input_value.checked_sub(amount + change) != Some(f.fee)
        || f.splits.iter().map(Split::released).sum::<u64>() > f.fee
    {
        return Err(Error::BalanceMismatch);
    }
    if f.fee == 0 {
        return Err(Error::ZeroFee);
    }
    let (recipient, hybrid_encrypted) = recipient.ok_or(Error::InvalidShape)?;
    Ok(PaymentReview {
        public: f.public,
        funded_notes,
        summary: PaymentSummary {
            network: f.network,
            account: f.account,
            expiry: f.expiry,
            joinsplits: f.splits.len(),
            total_inputs: u16::try_from(total_inputs).map_err(|_| Error::InvalidShape)?,
            input_value,
            recipient: recipient.clone(),
            amount,
            split_amounts_zat,
            memo,
            change,
            total_leaving_zat: amount + f.fee,
            fee: f.fee,
            hybrid_encrypted,
            rule_min_fee: f.rule_min_fee,
            request_id: f.request_id,
            sighash: f.sighash,
        },
    })
}
