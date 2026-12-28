//! Public synthetic pair. Use the independent SDK signer to obtain the expected
//! v7 effect ID and a real transaction for upstream spent-coin verification.
use super::*;
use zcash_address::{ToAddress as _, ZcashAddress};

pub struct Pair {
    pub parent: Unsigned,
    pub child: Unsigned,
    pub payment: Payment,
    pub recipient: [u8; 20],
}

impl PqWallet {
    pub fn linked_tex(&self, with_own_payment: bool) -> Result<Pair> {
        self.linked_tex_with_inputs(with_own_payment, 1)
    }

    pub fn linked_tex_with_inputs(&self, with_own_payment: bool, count: usize) -> Result<Pair> {
        self.linked_tex_from(0, 9, with_own_payment, count)
    }

    /// [`Self::linked_tex_with_inputs`] spending coins of funding transaction
    /// `source` through ephemeral key `ephemeral`, so several pairs fill one
    /// request.
    pub fn linked_tex_from(
        &self,
        source: u32,
        ephemeral: u32,
        with_own_payment: bool,
        count: usize,
    ) -> Result<Pair> {
        ensure!(
            (1..=vizor_vault_protocol::signing_limits::MAX_PQ_INPUTS).contains(&count),
            "input count"
        );
        let mut plan = self.move_out(2, ephemeral)?;
        let mut input = self.input(0)?;
        input.source = source;
        plan.inputs = vec![input; count];
        if with_own_payment {
            plan.outputs[0].value = Some(SEND_VALUE);
            plan.outputs.push(self.payment()?.outputs.remove(1));
        }
        let parent = self.build(&plan)?;
        let signed = Transaction::read(self.sign_itself(&parent)?.as_slice(), BranchId::Nu8)?;
        let mut coin = self.coin(2, ephemeral)?;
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
