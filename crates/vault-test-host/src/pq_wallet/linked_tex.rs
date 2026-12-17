//! Public synthetic pair. Use the independent SDK signer to obtain the expected
//! v7 effect ID and a real transaction for upstream spent-coin verification.
use super::*;
use vault_protocol::{AccountCommitment, RequestId, pq_transparent::PqTransparentRequest};
use zcash_address::{ToAddress as _, ZcashAddress};

pub struct Pair {
    pub parent: Unsigned,
    pub child: Unsigned,
    pub payment: Payment,
    pub recipient: [u8; 20],
}

impl PqWallet {
    pub fn linked_tex(&self, with_own_payment: bool) -> Result<Pair> {
        let mut plan = self.move_out(2, 9)?;
        if with_own_payment {
            plan.outputs[0].value = Some(SEND_VALUE);
            plan.outputs.push(self.payment()?.outputs.remove(1));
        }
        let parent = self.build(&plan)?;
        let signed = Transaction::read(self.sign_itself(&parent)?.as_slice(), BranchId::Nu8)?;
        let mut coin = self.coin(2, 9)?;
        coin.value = signed.transparent_bundle().context("bridge")?.vout[0]
            .value()
            .into_u64();
        coin.claimed_outpoint = Some((*signed.txid().as_ref(), 0));
        let recipient = [0x61; 20];
        let payment = Payment {
            inputs: vec![],
            coins: vec![coin],
            outputs: vec![Output {
                to: Receiver::PublicKeyHash(recipient),
                value: None,
                origin: None,
            }],
            paths: vec![],
            memo: vec![],
            note: None,
            expiry_height: plan.expiry_height,
        };
        let mut child = self.tex_child(&payment, recipient, 10_000)?;
        child.mint = signed;
        Ok(Pair {
            parent,
            child,
            payment,
            recipient,
        })
    }

    pub fn tex_child(&self, payment: &Payment, recipient: [u8; 20], fee: u64) -> Result<Unsigned> {
        self.build_with_rule(
            payment,
            &zcash_primitives::transaction::fees::fixed::FeeRule::non_standard(zatoshis(fee)?),
            Some(ZcashAddress::from_tex(self.network, recipient).encode()),
        )
    }
}

impl Pair {
    pub fn request(
        &self,
        network: NetworkId,
        account: AccountCommitment,
        child: &[u8],
        proof: Option<&[u8; 64]>,
    ) -> PqTransparentRequest {
        PqTransparentRequest::linked_tex(
            RequestId::new([0x83; 32]),
            network,
            account,
            &self.parent.pczt,
            &self
                .parent
                .funding
                .iter()
                .map(Vec::as_slice)
                .collect::<Vec<_>>(),
            child,
            proof,
        )
        .unwrap()
    }
}
