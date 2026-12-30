use crate::facts::{Facts, Group, KeySwitchError as Error, Network, Output, Summary};
use std::collections::BTreeSet;

pub(crate) fn network(network: Network) -> Result<(), Error> {
    if network == Network::Mainnet {
        return Err(Error::MainnetBlockedPendingAudit);
    }
    Ok(())
}

// The v7 decoder already checks the version, group ID and ordered maps.
pub(crate) fn shape(
    nu9: bool,
    expiry: u32,
    tip: u32,
    splits: usize,
    spends: usize,
) -> Result<(), Error> {
    if !nu9 || !(1..=2).contains(&splits) || spends > 3 - splits {
        return Err(Error::InvalidShape);
    }
    if expiry <= tip || expiry >= 500_000_000 {
        return Err(Error::InvalidExpiry);
    }
    Ok(())
}

/// Cannot be constructed or edited by the caller. Drop to cancel.
#[derive(Debug)]
pub struct Review {
    summary: Summary,
    first: [u8; 32],
    commitment: [u8; 64],
}

/// Single-use authorization of the exact reviewed statement.
pub struct Approved(Review);

impl Review {
    pub fn summary(&self) -> &Summary {
        &self.summary
    }

    /// Compare with the displayed review, including its digest, at confirmation.
    pub fn approve(self, displayed: &Summary) -> Result<Approved, Error> {
        if &self.summary != displayed {
            return Err(Error::ReviewChanged);
        }
        Ok(Approved(self))
    }
}

impl Approved {
    pub(crate) fn statement(&self) -> (&Summary, &[u8; 32], &[u8; 64]) {
        (&self.0.summary, &self.0.first, &self.0.commitment)
    }
}

#[derive(Default)]
struct Totals {
    spent: BTreeSet<[u8; 32]>,
    inputs: u64,
    outputs: u64,
}

impl Totals {
    fn add(&mut self, group: &Group, outputs: &[Output]) -> Result<i128, Error> {
        for nf in group.nullifiers {
            if !self.spent.insert(nf) {
                return Err(Error::DuplicateNullifier);
            }
        }
        for o in outputs {
            if !o.empty_memo {
                return Err(Error::NonEmptyMemo);
            }
            if o.value > 0 && !o.internal {
                return Err(Error::ExternalRecipient);
            }
            // HWKS has no explicit hybrid flag. Reject any encryption outside
            // the deterministic random-payload construction, including hybrid.
            if !o.random_encryption_matches {
                return Err(Error::HybridNotSupported);
            }
        }
        // At most 30 checked money amounts per request.
        let incoming = group.inputs.iter().sum::<u64>();
        let outgoing = outputs.iter().map(|o| o.value).sum::<u64>();
        let balance = i128::from(incoming) - i128::from(outgoing);
        if balance != i128::from(group.declared_balance) {
            return Err(Error::BalanceMismatch);
        }
        self.inputs += incoming;
        self.outputs += outgoing;
        Ok(balance)
    }
}

pub(crate) fn review(f: Facts) -> Result<Review, Error> {
    network(f.network)?;
    if f.commitment != f.declared_commitment {
        return Err(Error::CommitmentMismatch);
    }
    let mut totals = Totals::default();
    let mut ironwood = 0;
    for (group, outputs) in &f.splits {
        ironwood += totals.add(group, outputs)?;
    }
    let mut orchard = 0;
    for group in &f.spends {
        orchard += totals.add(group, &[])?;
    }
    if ironwood != i128::from(f.ironwood_delta)
        || orchard != i128::from(f.orchard_delta)
        || totals.inputs.checked_sub(totals.outputs) != Some(f.fee)
    {
        return Err(Error::BalanceMismatch);
    }
    if f.fee > f.rule_min_fee {
        return Err(Error::FeeExceedsMinimum);
    }
    Ok(Review {
        first: f.splits.first().ok_or(Error::InvalidShape)?.0.nullifiers[0],
        commitment: f.commitment,
        summary: Summary {
            network: f.network,
            account: f.account,
            expiry: f.expiry,
            joinsplits: f.splits.len(),
            orchard_spends: f.spends.len(),
            input_value: totals.inputs,
            switched_value: totals.outputs,
            fee: f.fee,
            rule_min_fee: f.rule_min_fee,
            request_id: f.request_id,
            sighash: f.sighash,
        },
    })
}
