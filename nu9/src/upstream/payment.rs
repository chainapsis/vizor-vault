//! HWKS v14 shielded-only payment. ZIWP precedes note selection and does
//! not contain the transaction, notes or ciphertexts needed for approval.
use super::{
    Account, Error, key_switch,
    rebuild::check_ciphertext,
    sighash,
    wire::{self, IRON, Reader},
};
use crate::{
    Network, PaymentReview,
    facts::{PaymentFacts, PaymentOutput, PaymentSplit},
    policy::pq_shielded,
};
use orchard::{
    NoteVersion, bundle::commitments::OpaquePayloadHash, hardware_wallet::JoinSplitNotes,
    note_encryption::JoinSplitOutput,
};
use zcash_address::unified::{Address, Container, Encoding, Receiver};
use zcash_primitives::transaction::v7::{
    BundleId, BundleType, ironwood_joinsplit::JoinSplit, pq_shielded::FeeInputs,
};
use zcash_protocol::{
    consensus::{BranchId, NetworkType},
    memo::MemoBytes,
    value::{ZatBalance, Zatoshis},
};
use zip32::Scope;

pub(super) const TAG: u8 = 1;

fn recipient(network: Network, bytes: &[u8], to: [u8; 43]) -> Result<Option<String>, Error> {
    if bytes.is_empty() {
        return Ok(None);
    }
    if bytes.len() > pq_shielded::MAX_ADDRESS_BYTES {
        return Err(Error::HybridNotSupported);
    }
    let text = std::str::from_utf8(bytes).map_err(|_| Error::InvalidWire)?;
    let (chain, _, ua) = Address::decode(text).map_err(|_| Error::InvalidWire)?;
    let expected = match network {
        Network::Mainnet => return Err(Error::MainnetBlockedPendingAudit),
        Network::Testnet => NetworkType::Test,
        Network::Regtest => NetworkType::Regtest,
    };
    if chain != expected
        || !ua.metadata_items().is_empty()
        || ua.encode(&chain) != text
        || !ua.contains_receiver(&Receiver::Orchard(to))
    {
        return Err(Error::OutputMismatch);
    }
    Ok(Some(text.to_owned()))
}

fn split<const N: usize>(
    a: &Account,
    open: &mut Reader<'_>,
    effects: &mut Reader<'_>,
) -> Result<(PaymentSplit, JoinSplit), Error> {
    let notes = open.inputs::<N>(NoteVersion::V3)?;
    let mut fields = Vec::with_capacity(N);
    for _ in 0..N {
        let output = open.output()?;
        let address = recipient(
            a.network,
            open.prefixed()?,
            output.parts.0.to_raw_address_bytes(),
        )?;
        fields.push((output, address));
    }
    // Common checks V3 ownership even for padding and derives output rho
    // from the corresponding recomputed input nullifier.
    let checked = JoinSplitNotes::new(
        &a.switched,
        notes,
        std::array::from_fn::<_, N, _>(|i| fields[i].0.parts),
    )
    .map_err(|_| Error::InvalidInput)?;
    let mut inputs = Vec::with_capacity(N);
    for (input, nf) in notes.iter().zip(checked.nullifiers()) {
        if effects.array()? != nf.to_bytes() {
            return Err(Error::NullifierMismatch);
        }
        inputs.push((input.value().inner(), nf.to_bytes()));
    }
    let declared_balance = i64::from_le_bytes(effects.array()?);
    let mut outputs = Vec::with_capacity(N);
    let mut sealed = Vec::with_capacity(N);
    for (i, ((field, recipient), note)) in fields.into_iter().zip(checked.outputs()).enumerate() {
        let value = note.value().inner();
        // The wallet uses the external OVK for the first output and
        // throwaway padding. Change must also be independently owned.
        let scope = if i == 0 || value == 0 {
            Scope::External
        } else {
            Scope::Internal
        };
        let output =
            JoinSplitOutput::rebuild(&a.switched.to_ovk(scope), *note, *field.memo.as_array())
                .map_err(|_| Error::OutputMismatch)?;
        outputs.push(PaymentOutput {
            value,
            recipient,
            internal: a.switched.scope_for_address(&note.recipient()) == Some(Scope::Internal),
            memo: (field.memo != MemoBytes::empty()).then(|| field.memo.as_slice().to_vec()),
            random_encryption_matches: check_ciphertext(effects, &output)?,
        });
        sealed.push(output);
    }
    Ok((
        PaymentSplit {
            inputs,
            outputs,
            declared_balance,
        },
        JoinSplit {
            nullifiers: checked.nullifiers().to_vec(),
            value_balance: ZatBalance::from_i64(checked.value_balance())
                .map_err(|_| Error::BalanceMismatch)?,
            outputs: sealed,
        },
    ))
}

impl Account {
    pub fn review_pq_shielded(&self, bytes: &[u8], tip: u32) -> Result<PaymentReview, Error> {
        key_switch::network(self.network)?;
        let (tx, mut open) = wire::envelope(bytes, b"HWKS\x0e\x05")?;
        let count = usize::from(open.byte()?);
        let header = tx.header();
        pq_shielded::shape(
            header.consensus_branch_id == BranchId::Nu9.into(),
            header.expiry_height,
            tip,
            count,
        )?;
        let ([effect], [auth]) = (tx.effect_bundles(), tx.auth_bundles()) else {
            return Err(Error::InvalidShape);
        };
        if effect.bundle != IRON
            || auth.bundle != IRON
            || auth.data.len() != 32
            || tx
                .value_pool_deltas()
                .iter()
                .any(|d| !matches!(d.bundle, IRON | BundleId::FEE))
        {
            return Err(Error::InvalidShape);
        }
        let fee = tx
            .value_pool_delta(BundleType::FEE)
            .checked_neg()
            .and_then(|v| Zatoshis::from_nonnegative_i64(v).ok())
            .ok_or(Error::BalanceMismatch)?;
        let mut effects = Reader(&effect.data);
        if usize::from(effects.byte()?) != count {
            return Err(Error::InvalidShape);
        }
        let mut splits = Vec::with_capacity(count);
        let mut rebuilt = Vec::with_capacity(count);
        let mut two = 0;
        for j in 0..count {
            let dimensions = open.array::<2>()?;
            if dimensions != effects.array()? {
                return Err(Error::InvalidShape);
            }
            let (facts, js) = match dimensions {
                [5, 5] => split::<5>(self, &mut open, &mut effects)?,
                [2, 2] if j + 1 == count => {
                    two = 1;
                    split::<2>(self, &mut open, &mut effects)?
                }
                _ => return Err(Error::InvalidShape),
            };
            splits.push(facts);
            rebuilt.push(js);
        }
        open.end()?;
        if effects.byte()? != TAG {
            return Err(Error::InvalidShape);
        }
        let mut hashes = Vec::new();
        for _ in rebuilt.iter().flat_map(|js| &js.outputs) {
            hashes
                .push(OpaquePayloadHash::from_bytes(effects.take(32)?).ok_or(Error::InvalidWire)?);
        }
        effects.end()?;
        let rule = FeeInputs::Payment {
            two,
            five: count - two,
        };
        pq_shielded::review(PaymentFacts {
            network: self.network,
            account: self.index,
            public: *self.public_key(),
            expiry: header.expiry_height,
            splits,
            ironwood_delta: tx.value_pool_delta(BundleType::IRONWOOD),
            fee: fee.into_u64(),
            rule_min_fee: rule.minimum_fee().ok_or(Error::InvalidShape)?.into_u64(),
            request_id: blake2b_simd::Params::new()
                .hash_length(32)
                .personal(b"VaultPqPayReview")
                .hash(bytes)
                .as_bytes()
                .try_into()
                .expect("32-byte digest"),
            sighash: sighash::digest(&tx, &rebuilt, None, &hashes)?,
        })
    }
}
