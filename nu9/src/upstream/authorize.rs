use super::{Account, Error, sighash};
use crate::Approved;
use orchard::{
    hardware_wallet::device::{Device, KEY, KeySwitchDeviceKey},
    note::Nullifier,
};
use rand_core::{OsRng, RngCore};
use std::time::{Duration, Instant};

pub struct Proof {
    pub bytes: Vec<u8>,
    pub proving_time: Duration,
    pub synthesis_and_proving_time: Duration,
}

impl Account {
    fn checked_first(&self, approved: &Approved) -> Result<Nullifier, Error> {
        let (summary, nf, commitment) = approved.statement();
        let first = Option::from(Nullifier::from_bytes(nf)).ok_or(Error::InvalidInput)?;
        if self.network != summary.network
            || self.index != summary.account
            || &sighash::commitment(self, &first) != commitment
        {
            return Err(Error::ReviewChanged);
        }
        Ok(first)
    }

    /// Only the device proof belongs in a Key Switch reply.
    pub fn authorize(&self, approved: Approved) -> Result<Proof, Error> {
        let first = self.checked_first(&approved)?;
        let sk = self.spending_key()?;
        let key = KeySwitchDeviceKey::decode(KEY).map_err(|_| Error::ProofFailed)?;
        let start = Instant::now();
        let witness = key
            .synthesize_for_key_switch(&sk, &first, &approved.statement().0.sighash)
            .map_err(|_| Error::ProofFailed)?;
        let device = Device {
            fill_random: |seed| OsRng.try_fill_bytes(seed).is_ok(),
            image_cache_buffers: |_| Vec::new(),
        };
        let proving = Instant::now();
        let bytes = witness
            .prove(&key, device)
            .map_err(|_| Error::ProofFailed)?;
        Ok(Proof {
            bytes,
            proving_time: proving.elapsed(),
            synthesis_and_proving_time: start.elapsed(),
        })
    }
}

pub struct PaymentSignature {
    pub bytes: [u8; bonsai::SIGNATURE_BYTES],
    pub signing_time: Duration,
}

impl Account {
    /// The range and digest are exclusively those in the consumed approval.
    ///
    /// ```compile_fail
    /// use vault_nu9_adapter::{Account, Approved};
    /// fn wrong(a: &Account, token: Approved) { a.sign_pq_shielded(token).unwrap(); }
    /// ```
    /// ```compile_fail
    /// use vault_nu9_adapter::{Account, ApprovedPqShieldedPayment};
    /// fn wrong(a: &Account, token: ApprovedPqShieldedPayment) { a.authorize(token).unwrap(); }
    /// ```
    /// ```compile_fail
    /// use vault_nu9_adapter::{Account, ApprovedPqShieldedPayment};
    /// fn twice(a: &Account, token: ApprovedPqShieldedPayment) {
    ///     a.sign_pq_shielded(token).unwrap();
    ///     a.sign_pq_shielded(token).unwrap();
    /// }
    /// ```
    pub fn sign_pq_shielded(
        &self,
        approved: crate::ApprovedPqShieldedPayment,
    ) -> Result<PaymentSignature, Error> {
        use orchard::hardware_wallet::{BONSAI_V2, payment_message};
        let (summary, public) = approved.statement();
        if self.network != summary.network
            || self.index != summary.account
            || self.public_key() != public
        {
            return Err(Error::ReviewChanged);
        }
        let message = payment_message(&summary.sighash, &(0..summary.total_inputs));
        let key = super::keys::signer(&self.spending_key()?);
        let start = Instant::now();
        let bytes = key
            .sign(&message, BONSAI_V2.context)
            .map_err(|_| Error::SigningFailed)?;
        let signing_time = start.elapsed();
        if !bonsai::verify(public, &message, BONSAI_V2.context, &bytes) {
            return Err(Error::SigningFailed);
        }
        Ok(PaymentSignature {
            bytes,
            signing_time,
        })
    }
}
