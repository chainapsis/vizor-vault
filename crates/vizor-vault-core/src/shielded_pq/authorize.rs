use super::{
    Account, ApprovedKeySwitch, ApprovedPqShieldedPayment, KeySwitchError as Error, sighash, signer,
};
use crate::inline_key_slot::InlineKeySlot;
use orchard::{
    hardware_wallet::device::{Device, KEY, KeySwitchDeviceKey},
    note::Nullifier,
};
use rand_core::{OsRng, RngCore};
use zeroize::{Zeroize, Zeroizing};

/// Device authorization only. The companion verifies against the complete transaction.
pub struct Proof {
    pub bytes: Vec<u8>,
}

impl Account {
    fn checked_first(&self, approved: &ApprovedKeySwitch) -> Result<Nullifier, Error> {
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

    /// ```compile_fail,E0308
    /// use vizor_vault_core::{bonsai::sign_coin_member, spend::ValidatedSpend, shielded_pq::ApprovedKeySwitch};
    /// fn wrong(m: ValidatedSpend, token: ApprovedKeySwitch) { sign_coin_member(m, token, &[]).unwrap(); }
    /// ```
    /// ```compile_fail,E0308
    /// use vizor_vault_core::{bonsai::sign_coin_member, spend::ValidatedSpend, shielded_pq::ApprovedPqShieldedPayment};
    /// fn wrong(m: ValidatedSpend, token: ApprovedPqShieldedPayment) { sign_coin_member(m, token, &[]).unwrap(); }
    /// ```
    /// Only the device proof belongs in a Key Switch reply.
    ///
    /// ```compile_fail,E0382
    /// use vizor_vault_core::shielded_pq::{Account, ApprovedKeySwitch};
    /// fn twice(a: &Account, token: ApprovedKeySwitch) {
    ///     a.authorize(token).unwrap();
    ///     a.authorize(token).unwrap();
    /// }
    /// ```
    /// ```compile_fail,E0308
    /// use vizor_vault_core::{shielded_pq::Account, signing_round_verification::ApprovedPaymentMember};
    /// fn wrong(a: &Account, token: ApprovedPaymentMember) { a.authorize(token).unwrap(); }
    /// ```
    /// ```compile_fail,E0308
    /// use vizor_vault_core::{shielded_pq::Account, signing_round_verification::ApprovedPaymentMember};
    /// fn wrong(a: &Account, token: ApprovedPaymentMember) { a.sign_pq_shielded(token).unwrap(); }
    /// ```
    pub fn authorize(&self, approved: ApprovedKeySwitch) -> Result<Proof, Error> {
        let first = self.checked_first(&approved)?;
        let mut slot = InlineKeySlot::empty();
        let sk = self.spending_key(&mut slot)?;
        let key = KeySwitchDeviceKey::decode(KEY).map_err(|_| Error::ProofFailed)?;
        let witness = key
            .synthesize_for_key_switch(sk, &first, &approved.statement().0.sighash)
            .map_err(|_| Error::ProofFailed)?;
        let device = Device {
            fill_random: |seed| OsRng.try_fill_bytes(seed).is_ok(),
            // Keep the prover uncached until a device-measured memory budget is available.
            image_cache_buffers: |_| Vec::new(),
        };
        let bytes = witness
            .prove(&key, device)
            .map_err(|_| Error::ProofFailed)?;
        Ok(Proof { bytes })
    }
}

/// Borrow the verified signature without moving the array out of its wiping owner.
///
/// ```compile_fail,E0616
/// use vizor_vault_core::shielded_pq::PaymentSignature;
/// fn copy_out(s: PaymentSignature) { let _copy = s.bytes; }
/// ```
pub struct PaymentSignature {
    bytes: Box<Zeroizing<[u8; bonsai_lite::SIGNATURE_BYTES]>>,
}

impl PaymentSignature {
    pub fn as_bytes(&self) -> &[u8; bonsai_lite::SIGNATURE_BYTES] {
        &self.bytes
    }
}

impl Account {
    /// The range and digest are exclusively those in the consumed approval.
    ///
    /// ```compile_fail,E0308
    /// use vizor_vault_core::shielded_pq::{Account, ApprovedKeySwitch};
    /// fn wrong(a: &Account, token: ApprovedKeySwitch) { a.sign_pq_shielded(token).unwrap(); }
    /// ```
    /// ```compile_fail,E0308
    /// use vizor_vault_core::shielded_pq::{Account, ApprovedPqShieldedPayment};
    /// fn wrong(a: &Account, token: ApprovedPqShieldedPayment) { a.authorize(token).unwrap(); }
    /// ```
    /// ```compile_fail,E0382
    /// use vizor_vault_core::shielded_pq::{Account, ApprovedPqShieldedPayment};
    /// fn twice(a: &Account, token: ApprovedPqShieldedPayment) {
    ///     a.sign_pq_shielded(token).unwrap();
    ///     a.sign_pq_shielded(token).unwrap();
    /// }
    /// ```
    pub fn sign_pq_shielded(
        &self,
        approved: ApprovedPqShieldedPayment,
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
        let mut slot = InlineKeySlot::empty();
        let key = signer(&mut orchard::hardware_wallet::DeviceSecrets::derive(
            self.spending_key(&mut slot)?,
        ));
        let mut bytes = Box::new(Zeroizing::new([0; bonsai_lite::SIGNATURE_BYTES]));
        // Borrow the return slot directly so moving the array cannot leave an
        // unwiped stack copy. Repeat the deterministic computation independently.
        for pass in 0..2 {
            let mut result = key.sign(&message, BONSAI_V2.context);
            let signature = result.as_mut().map_err(|_| Error::SigningFailed)?;
            let matches = if pass == 0 {
                bytes.copy_from_slice(signature);
                true
            } else {
                bytes.as_slice() == signature
            };
            signature.zeroize();
            if !matches {
                return Err(Error::SigningFailed);
            }
        }
        if !bonsai_lite::is_canonical(public, &message, BONSAI_V2.context, bytes.as_slice()) {
            return Err(Error::SigningFailed);
        }
        Ok(PaymentSignature { bytes })
    }
}
