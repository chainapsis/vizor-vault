//! HWKS v16 shielded-only payment.
use super::{
    Account, KeySwitchError as Error, PaymentReview, facts::PaymentFacts, pq_shielded, rebuild,
    sighash, wire,
};
use zcash_primitives::transaction::v7::pq_shielded::FeeInputs;
use zcash_protocol::consensus::BranchId;

impl Account {
    pub fn review_pq_shielded(&self, bytes: &[u8], tip: u32) -> Result<PaymentReview, Error> {
        let (terms, mut r) = wire::start(bytes, b"HWKS\x10\x03")?;
        let count = terms.count;
        pq_shielded::shape(
            terms.header.consensus_branch_id == u32::from(BranchId::Nu9),
            terms.header.expiry_height,
            tip,
            count,
        )?;
        let mut splits = Vec::with_capacity(count);
        let mut tx = rebuild::Transaction::default();
        let mut two = 0;
        for j in 0..count {
            splits.push(match r.array()? {
                [5, 5] => tx.split::<5, 5>(self, rebuild::Spend::Payment, &mut r)?,
                [2, 2] if j + 1 == count => {
                    two = 1;
                    tx.split::<2, 2>(self, rebuild::Spend::Payment, &mut r)?
                }
                _ => return Err(Error::InvalidShape),
            });
        }
        // HWKS v16 lists spent coins, then created coins. Each list starts
        // with a one-byte count. Vault only reviews shielded transfers.
        if r.byte()? != 0 || r.byte()? != 0 {
            return Err(Error::UnsupportedCoins);
        }
        r.end()?;
        let rule = FeeInputs::Payment {
            two,
            five: count - two,
        };
        pq_shielded::review(PaymentFacts {
            network: self.network,
            account: self.index,
            public: *self.public_key(),
            expiry: terms.header.expiry_height,
            splits,
            fee: terms.fee,
            rule_min_fee: rule.minimum_fee().ok_or(Error::InvalidShape)?.into_u64(),
            request_id: rebuild::request_id(bytes, b"VaultPqPayReview"),
            sighash: sighash::verify(&terms, &tx, None, &[])?,
        })
    }
}
