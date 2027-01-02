use super::facts::{ExternalOutput, Facts, KeySwitchError as Error, Output, Split, Summary};

pub(super) fn shape(nu9: bool, expiry: u32, tip: u32, splits: usize) -> Result<(), Error> {
    match splits {
        0 => return Err(Error::InvalidShape),
        1..=2 => {}
        _ => return Err(Error::TooLarge),
    }
    super::validate_header(nu9, expiry, tip)
}

/// Cannot be constructed or edited by the caller. Drop to cancel.
pub struct KeySwitchReview {
    summary: Summary,
    funded_notes: usize,
    first: [u8; 32],
    commitment: [u8; 64],
}

impl std::fmt::Debug for KeySwitchReview {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("KeySwitchReview").finish_non_exhaustive()
    }
}

/// Single-use authorization of the exact reviewed statement.
pub struct ApprovedKeySwitch(KeySwitchReview);

impl KeySwitchReview {
    /// Display count from the reconstructed inputs, excluding zero-value padding.
    pub fn funded_notes(&self) -> usize {
        self.funded_notes
    }

    pub fn summary(&self) -> &Summary {
        &self.summary
    }

    /// Compare with the displayed review, including its digest, at confirmation.
    pub fn approve(self, displayed: &Summary) -> Result<ApprovedKeySwitch, Error> {
        if &self.summary != displayed {
            return Err(Error::ReviewChanged);
        }
        Ok(ApprovedKeySwitch(self))
    }
}

impl ApprovedKeySwitch {
    pub(super) fn statement(&self) -> (&Summary, &[u8; 32], &[u8; 64]) {
        (&self.0.summary, &self.0.first, &self.0.commitment)
    }
}

#[derive(Default)]
struct Totals {
    inputs: u64,
    funded_notes: usize,
    outputs: u64,
    moved: u64,
    external: Vec<ExternalOutput>,
}

impl Totals {
    fn add_inputs(&mut self, values: impl Iterator<Item = u64>) {
        for value in values {
            self.inputs += value;
            self.funded_notes += usize::from(value > 0);
        }
    }

    fn add_outputs(&mut self, outputs: &[Output]) -> Result<(), Error> {
        for o in outputs {
            self.outputs += o.value;
            // Only locally derived change and zero-value padding lack a recipient.
            if o.recipient.is_none() {
                if o.memo.is_some() {
                    return Err(Error::NonEmptyMemo);
                }
                self.moved += o.value;
            } else {
                if o.value == 0 {
                    return Err(Error::OutputMismatch);
                }
                self.external.push(ExternalOutput {
                    address: o.recipient.clone().ok_or(Error::ExternalRecipient)?,
                    amount_zat: o.value,
                    memo: o
                        .memo
                        .as_deref()
                        .map(super::pq_shielded::memo_text)
                        .transpose()?,
                });
            }
        }
        Ok(())
    }
}

pub(super) fn review(f: Facts) -> Result<KeySwitchReview, Error> {
    let mut totals = Totals::default();
    for split in &f.splits {
        totals.add_inputs(split.inputs.iter().map(|(value, _)| *value));
        totals.add_outputs(&split.outputs)?;
    }
    for group in &f.spends {
        totals.add_inputs(group.inputs.into_iter());
    }
    if totals.inputs.checked_sub(totals.outputs) != Some(f.fee)
        || f.splits.iter().map(Split::released).sum::<u64>() > f.fee
    {
        return Err(Error::BalanceMismatch);
    }
    if f.fee == 0 {
        return Err(Error::ZeroFee);
    }
    if totals.external.is_empty() && totals.moved == 0 {
        return Err(Error::MissingChange);
    }
    Ok(KeySwitchReview {
        first: f
            .splits
            .first()
            .and_then(|s| s.inputs.first())
            .ok_or(Error::InvalidShape)?
            .1,
        commitment: f.commitment,
        funded_notes: totals.funded_notes,
        summary: Summary {
            network: f.network,
            account: f.account,
            expiry: f.expiry,
            joinsplits: f.splits.len(),
            orchard_spends: f.spends.len(),
            orchard_released_zat: u64::try_from(f.spends.iter().map(|g| g.balance).sum::<i64>())
                .map_err(|_| Error::BalanceMismatch)?,
            input_value: totals.inputs,
            self_upgrade_only: totals.external.is_empty(),
            external_outputs: totals.external,
            moved_to_new_keys_zat: totals.moved,
            total_leaving_zat: totals.inputs - totals.moved,
            fee: f.fee,
            rule_min_fee: f.rule_min_fee,
            request_id: f.request_id,
            sighash: f.sighash,
        },
    })
}
