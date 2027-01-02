//! One independent HWKS member. The approval owns both the immutable request
//! and its displayed review. The caller cannot select the signing primitive.
use super::*;
use vizor_vault_core::shielded_pq::{Account, KeySwitchError, ReviewedRequest};

pub struct PreparedHwksRound {
    request: SigningRoundRequest,
    review: ReviewedRequest,
    binding: SigningRoundReviewBinding,
    identity: VaultViewingIdentityBinding,
    tip: u32,
}

impl PreparedHwksRound {
    pub(crate) fn prepare(
        identity: &VaultProcessViewingIdentity,
        request: SigningRoundRequest,
        tip: u32,
    ) -> Result<Self, KeySwitchError> {
        let (review, binding) = identity.signing_account().review_hwks(&request, tip)?;
        Ok(Self {
            request,
            review,
            binding,
            identity: identity.binding().clone(),
            tip,
        })
    }

    pub fn review(&self) -> &ReviewedRequest {
        &self.review
    }
    pub fn request(&self) -> &SigningRoundRequest {
        &self.request
    }
    pub fn binding(&self) -> SigningRoundReviewBinding {
        self.binding
    }

    pub fn approve(
        self,
        observed: SigningRoundReviewBinding,
    ) -> Result<NativeSigningRoundOperation<Self>, SigningRoundApprovalError> {
        if self.binding != observed {
            return Err(SigningRoundApprovalError::BindingMismatch);
        }
        NativeSigningRoundOperation::new(self)
    }
}

impl NativeSigningRoundOperation<PreparedHwksRound> {
    pub(crate) fn finish_hwks<G>(
        self,
        fresh: &VaultProcessViewingIdentity,
        account: Account,
        enter_key_switch: impl FnOnce() -> G,
    ) -> Result<CompletedSigningRound, SigningRoundFinishError> {
        use SigningRoundFinishError::{
            BindingMismatch, IdentityMismatch, Protocol, Revalidation, Signing,
        };
        let PreparedHwksRound {
            request,
            review,
            binding,
            identity,
            tip,
        } = self.prepared;
        if fresh.binding() != &identity {
            return Err(IdentityMismatch);
        }
        let (checked, hash) = account
            .review_request(fresh.signing_account().account_context(), &request, tip)
            .map_err(|_| Revalidation)?;
        if hash.as_bytes() != binding.as_bytes() {
            return Err(BindingMismatch);
        }
        let item = match (review, checked) {
            (ReviewedRequest::KeySwitch(shown), ReviewedRequest::KeySwitch(rebuilt)) => {
                let token = rebuilt
                    .approve(shown.summary())
                    .map_err(|_| BindingMismatch)?;
                let proof = {
                    let _scope = enter_key_switch();
                    account.authorize(token).map_err(|_| Signing)?
                };
                SigningRoundResponseItem::key_switch(proof.bytes)
            }
            (ReviewedRequest::PqShielded(shown), ReviewedRequest::PqShielded(rebuilt)) => {
                let summary = shown.summary();
                let token = rebuilt
                    .approve(summary, 0..summary.total_inputs)
                    .map_err(|_| BindingMismatch)?;
                let signature = account.sign_pq_shielded(token).map_err(|_| Signing)?;
                SigningRoundResponseItem::pq_shielded(signature.as_bytes().to_vec())
            }
            _ => return Err(BindingMismatch),
        }
        .map_err(|_| Protocol)?;
        let typed_response =
            SigningRoundResponse::new(&request, hash, vec![item]).map_err(|_| Protocol)?;
        let canonical_response = typed_response.encode_sensitive().map_err(|_| Protocol)?;
        Ok(CompletedSigningRound {
            typed_response,
            canonical_response,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::native_vault::{VaultDraft, VaultMaterial, seed_derivations_on_this_thread};
    use vizor_vault_protocol::{
        NetworkId, RequestFormat, RequestId, SigningRequest,
        logical_manifest::LogicalOperationId,
        signing_round::{ShieldedAuthorization, SigningRoundRequestChild},
    };

    // Synthetic HWKS v16 from the core host builders with the public
    // 24-word zero-entropy vector, account zero and expiry 5,000,000.
    const HYBRID_PAYMENT: &[u8] = include_bytes!("../../tests/hwks/hybrid-payment.hwks");
    const MAIN_HYBRID_PAYMENT: &[u8] =
        include_bytes!("../../tests/hwks/mainnet-hybrid-payment.hwks");
    const MAIN_PAY: &[u8] = include_bytes!("../../tests/hwks/mainnet-pay.hwks");
    const MAIN_PAYMENT: &[u8] = include_bytes!("../../tests/hwks/mainnet-payment.hwks");
    const SELF: &[u8] = include_bytes!("../../tests/hwks/self.hwks");
    const PAY: &[u8] = include_bytes!("../../tests/hwks/pay.hwks");
    const MAX: &[u8] = include_bytes!("../../tests/hwks/max.hwks");
    const PAYMENT: &[u8] = include_bytes!("../../tests/hwks/payment.hwks");

    // The device prover permits one proof per process. Keep other test work parallel.
    fn enter_key_switch() -> std::sync::MutexGuard<'static, ()> {
        static PROVER: std::sync::Mutex<()> = std::sync::Mutex::new(());
        PROVER.lock().unwrap()
    }

    fn vault(network: NetworkId) -> VaultMaterial {
        let mut words = [0u16; 24];
        words[23] = 102;
        VaultDraft::restore_for_network(&words, network)
            .unwrap()
            .complete_restore()
            .unwrap()
    }

    fn prepare(
        identity: &VaultProcessViewingIdentity,
        body: &[u8],
    ) -> Result<PreparedHwksRound, KeySwitchError> {
        let account = identity.signing_account().account_export();
        let format = if body[5] == 3 {
            RequestFormat::HwksPqShielded
        } else {
            RequestFormat::HwksKeySwitch
        };
        let child = SigningRequest::with_format(
            RequestId::new([9; 32]),
            account.network,
            account.account_commitment,
            format,
            body.to_vec(),
        )
        .unwrap();
        let request = SigningRoundRequest::new(
            LogicalOperationId::new([8; 32]),
            account.network,
            account.account_commitment,
            vec![SigningRoundRequestChild::new(0, child)],
        )
        .unwrap();
        identity.prepare_hwks_request(request)
    }

    #[test]
    fn hwks_only_the_selected_operation_can_use_its_lease() {
        let identity = vault(NetworkId::Testnet)
            .process_viewing_identity()
            .unwrap();
        for (body, other) in [
            (SELF, PAYMENT),
            (PAY, SELF),
            (MAX, PAY),
            (PAYMENT, PAY),
            (HYBRID_PAYMENT, PAYMENT),
        ] {
            let material = vault(NetworkId::Testnet);
            let before = seed_derivations_on_this_thread();
            let wrong = prepare(&identity, other).unwrap();
            let observed = wrong.binding();
            assert!(matches!(
                prepare(&identity, body).unwrap().approve(observed),
                Err(SigningRoundApprovalError::BindingMismatch)
            ));
            let other_lease = *wrong.approve(observed).unwrap().lease_bytes();
            let make = || {
                let prepared = prepare(&identity, body).unwrap();
                let binding = prepared.binding();
                prepared.approve(binding).unwrap()
            };
            assert!(matches!(
                material.finish_hwks_authorized(make(), &other_lease, None, &identity, || ()),
                Err(VaultSigningRoundFinishError::Round(
                    SigningRoundFinishError::LeaseMismatch
                ))
            ));
            assert_eq!(seed_derivations_on_this_thread(), before);

            let changed = crate::passphrase::NativePassphrase::from_utf8(Zeroizing::new(
                b"different test account".to_vec(),
            ))
            .unwrap();
            let foreign = make();
            let foreign_lease = *foreign.lease_bytes();
            assert!(matches!(
                vault(NetworkId::Testnet).finish_hwks_authorized(
                    foreign,
                    &foreign_lease,
                    Some(&changed),
                    &identity,
                    || ()
                ),
                Err(VaultSigningRoundFinishError::Round(
                    SigningRoundFinishError::IdentityMismatch
                ))
            ));

            let op = make();
            let lease = *op.lease_bytes();
            let signed = vault(NetworkId::Testnet)
                .finish_hwks_authorized(op, &lease, None, &identity, enter_key_switch)
                .unwrap();
            assert_eq!(
                signed.response().limit(),
                vizor_vault_protocol::signing_limits::PQ_RESPONSE
            );
            match signed.response().children()[0].authorization().unwrap() {
                ShieldedAuthorization::KeySwitch(bytes) => {
                    assert_eq!(body[5], 1);
                    assert!(bytes.len() > 50_000);
                }
                ShieldedAuthorization::PqShielded(bytes) => {
                    assert!(body == PAYMENT || body == HYBRID_PAYMENT);
                    assert_eq!(bytes.len(), 8954);
                }
            }
            assert!(matches!(
                vault(NetworkId::Testnet).finish_hwks_authorized(
                    make(),
                    &lease,
                    None,
                    &identity,
                    || ()
                ),
                Err(VaultSigningRoundFinishError::Round(
                    SigningRoundFinishError::LeaseMismatch
                ))
            ));
        }
    }

    #[test]
    fn mainnet_hwks_signs_only_for_the_reviewed_network() {
        let identity = vault(NetworkId::Mainnet)
            .process_viewing_identity()
            .unwrap();
        for body in [MAIN_PAY, MAIN_PAYMENT, MAIN_HYBRID_PAYMENT] {
            let approve = || {
                let prepared = prepare(&identity, body).unwrap();
                let binding = prepared.binding();
                prepared.approve(binding).unwrap()
            };
            let wrong = approve();
            let lease = *wrong.lease_bytes();
            let before = seed_derivations_on_this_thread();
            assert!(matches!(
                vault(NetworkId::Testnet).finish_hwks_authorized(
                    wrong,
                    &lease,
                    None,
                    &identity,
                    || ()
                ),
                Err(VaultSigningRoundFinishError::Round(
                    SigningRoundFinishError::IdentityMismatch
                ))
            ));
            assert_eq!(seed_derivations_on_this_thread(), before);
            let op = approve();
            let lease = *op.lease_bytes();
            let signed = vault(NetworkId::Mainnet)
                .finish_hwks_authorized(op, &lease, None, &identity, enter_key_switch)
                .unwrap();
            match signed.response().children()[0].authorization().unwrap() {
                ShieldedAuthorization::KeySwitch(proof) => {
                    assert!(body == MAIN_PAY && proof.len() > 50_000)
                }
                ShieldedAuthorization::PqShielded(signature) => assert!(
                    (body == MAIN_PAYMENT || body == MAIN_HYBRID_PAYMENT)
                        && signature.len() == vizor_vault_protocol::BONSAI_LITE_SIGNATURE_BYTES
                ),
            }
        }
    }
}
