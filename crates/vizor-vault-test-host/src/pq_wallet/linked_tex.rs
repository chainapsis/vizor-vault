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

    /// Build an ordinary TEX leg spending the same signed parent as the v7 fixture.
    pub fn v5_tex_child(&self, payment: &Payment) -> Result<Vec<u8>> {
        use pczt::roles::{creator::Creator, io_finalizer::IoFinalizer};
        let coin = payment.coins.first().context("TEX coin")?;
        let (txid, index) = coin.claimed_outpoint.context("TEX outpoint")?;
        let key = self.transparent_key(self.network, coin.key)?.public_key();
        let mut builder =
            builder(self.network, None).with_expiry_height(payment.expiry_height.into());
        builder
            .propose_version::<Infallible>(TxVersion::V5)
            .map_err(|e| anyhow!("{e:?}"))?;
        builder
            .add_transparent_p2pkh_input(
                key,
                OutPoint::new(txid, index),
                TxOut::new(
                    zatoshis(coin.value)?,
                    TransparentAddress::from_pubkey(&key).script().into(),
                ),
            )
            .map_err(|e| anyhow!("{e:?}"))?;
        let reserved: u64 = payment
            .outputs
            .iter()
            .filter_map(|output| output.value)
            .sum();
        let fee = 10_000;
        for output in &payment.outputs {
            add_output(
                &mut builder,
                output.to,
                zatoshis(output.value.unwrap_or(coin.value - reserved - fee))?,
                &MemoBytes::empty(),
            )?;
        }
        let rule =
            zcash_primitives::transaction::fees::fixed::FeeRule::non_standard(zatoshis(fee)?);
        let mut parts = builder
            .build_for_pczt(rand::rng(), &rule)
            .map_err(|e| anyhow!("{e:?}"))?
            .pczt_parts;
        let derivation = coin.derivations[0].parse()?;
        let addresses = payment
            .outputs
            .iter()
            .map(|output| match output.to {
                Receiver::PublicKeyHash(hash) => {
                    Ok(ZcashAddress::from_tex(self.network, hash).encode())
                }
                _ => Err(anyhow!("expected a TEX output")),
            })
            .collect::<Result<Vec<_>>>()?;
        parts
            .transparent
            .as_mut()
            .context("ordinary bundle")?
            .update_with(|mut bundle| {
                bundle.update_input_with(0, |mut input| {
                    input.set_bip32_derivation(key.serialize(), derivation);
                    Ok(())
                })?;
                for (index, address) in addresses.into_iter().enumerate() {
                    bundle.update_output_with(index, |mut output| {
                        output.set_user_address(address);
                        Ok(())
                    })?;
                }
                Ok(())
            })
            .map_err(|e| anyhow!("{e:?}"))?;
        let created = Creator::build_from_parts(parts).context("create ordinary TEX PCZT")?;
        let finalized = IoFinalizer::new(created)
            .finalize_io()
            .map_err(|e| anyhow!("{e:?}"))?;
        crate::fixture::signer_view_bytes(&finalized.serialize().map_err(|e| anyhow!("{e:?}"))?)
    }

    pub fn tex_child(&self, payment: &Payment, recipient: [u8; 20], fee: u64) -> Result<Unsigned> {
        self.build_with_rule(
            payment,
            &zcash_primitives::transaction::fees::fixed::FeeRule::non_standard(zatoshis(fee)?),
            Some(ZcashAddress::from_tex(self.network, recipient).encode()),
        )
    }
}
