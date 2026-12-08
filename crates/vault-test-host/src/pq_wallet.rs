//! Wallet side of a post-quantum transparent payment, for tests.
//!
//! It funds coins at post-quantum keys, writes the unsigned PCZT a wallet
//! would export, and completes a transaction from returned signatures. Like the
//! upstream wallet it sends change back to the key it spends from. Every field
//! can be made wrong so that a signer can be shown to refuse it.

use std::convert::Infallible;

use anyhow::{Context as _, Result, anyhow, ensure};
use pq_keys::{
    PqKeyIndex, PqKeyOrigin, PqKeyPolicy, PqKeyScope, PqSignRequest, PqSigner as _, SeedPqSigner,
};
use pq_pczt::v3::Pczt;
use pq_primitives::transaction::{
    Authorized, Transaction, TransactionData, TxVersion,
    builder::{BuildConfig, Builder, BundlePadding, PcztParts},
    fees::zip317::FeeRule,
    pq::pczt::KeyOrigin,
    v7::{PqTxOut, pq_outpoint},
};
use pq_protocol::{
    consensus::{
        BlockHeight, BranchId, MainNetwork, NetworkType, NetworkUpgrade, Parameters, TestNetwork,
    },
    memo::MemoBytes,
    value::Zatoshis,
};
use pq_transparent::{
    address::TransparentAddress,
    bundle::{self, OutPoint, TxOut},
    pq::{ParameterSet, single_key},
};
use secp256k1::{PublicKey, SecretKey};
use secrecy::{ExposeSecret as _, SecretVec};
use zip32::{AccountId, fingerprint::SeedFingerprint};

/// Where this wallet assumes NU8. Any height after NU7 works.
pub const TARGET_HEIGHT: u32 = 5_000_000;
pub const EXPIRY_HEIGHT: u32 = TARGET_HEIGHT + 100;
pub const COIN_VALUE: u64 = 1_500_000;
pub const SEND_VALUE: u64 = 500_000;
const FUNDS: u64 = 40_000_000;

/// A wallet schedule, independent of the signer's own parameters.
#[derive(Clone, Copy, Debug)]
struct Schedule(NetworkType);

impl Parameters for Schedule {
    fn network_type(&self) -> NetworkType {
        self.0
    }

    fn activation_height(&self, upgrade: NetworkUpgrade) -> Option<BlockHeight> {
        match (upgrade, self.0) {
            (NetworkUpgrade::Nu8, _) => Some(TARGET_HEIGHT.into()),
            (_, NetworkType::Main) => MainNetwork.activation_height(upgrade),
            _ => TestNetwork.activation_height(upgrade),
        }
    }
}

/// A key origin as it appears in the request, true or not.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Origin {
    pub seed_fingerprint: [u8; 32],
    pub account: u32,
    pub key_index: u32,
    pub profile: u8,
    pub derivation_version: u8,
}

impl From<Origin> for KeyOrigin {
    fn from(origin: Origin) -> Self {
        Self::new(
            origin.seed_fingerprint,
            origin.account,
            origin.key_index,
            origin.profile,
            origin.derivation_version,
        )
    }
}

#[derive(Clone, Debug)]
pub struct Input {
    /// The key the coin is really paid to.
    pub key_index: u32,
    /// That key as the signer exported it, instead of as this wallet derives it.
    pub exported_key: Option<[u8; 40]>,
    pub origin: Option<Origin>,
    /// Claims this value instead of the funded one.
    pub claimed_value: Option<u64>,
    /// Claims this outpoint instead of the funded one.
    pub claimed_outpoint: Option<([u8; 32], u32)>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Receiver {
    P2pkh,
    P2sh,
    PqTransparent([u8; 32]),
    Ironwood,
}

#[derive(Clone, Debug)]
pub struct Output {
    pub to: Receiver,
    /// `None` takes what is left after the conventional fee.
    pub value: Option<u64>,
    pub origin: Option<Origin>,
}

#[derive(Clone, Debug)]
pub struct Payment {
    pub mainnet: bool,
    pub inputs: Vec<Input>,
    pub legacy_input: bool,
    pub outputs: Vec<Output>,
    pub expiry_height: u32,
}

/// What the wallet exports and retains.
pub struct Unsigned {
    pub pczt: Vec<u8>,
    pub funding: Vec<Vec<u8>>,
    pub fee: u64,
    network: NetworkType,
}

pub struct PqWallet {
    seed: SecretVec<u8>,
}

impl PqWallet {
    /// The public entropy-zero BIP-39 vector. It holds no funds.
    pub fn public(passphrase: &str) -> Result<Self> {
        let mnemonic = bip39::Mnemonic::from_entropy(&[0; 32]).map_err(|e| anyhow!("{e}"))?;
        Ok(Self {
            seed: SecretVec::new(mnemonic.to_seed_normalized(passphrase).to_vec()),
        })
    }

    pub fn seed(&self) -> &[u8] {
        self.seed.expose_secret()
    }

    pub fn origin(&self, key_index: u32) -> Result<Origin> {
        Ok(Origin {
            seed_fingerprint: SeedFingerprint::from_seed(self.seed())
                .context("seed length")?
                .to_bytes(),
            account: 0,
            key_index,
            profile: PqKeyPolicy::first_slice().profile.code(),
            derivation_version: 1,
        })
    }

    fn signer(&self, network: NetworkType) -> Result<SeedPqSigner<'_>> {
        SeedPqSigner::new(&self.seed, &Schedule(network), TARGET_HEIGHT.into())
            .map_err(|e| anyhow!("{e}"))
    }

    fn public_key(&self, network: NetworkType, key_index: u32) -> Result<[u8; 40]> {
        let index = PqKeyIndex::new(key_index).context("key index")?;
        Ok(self
            .signer(network)?
            .keygen_public(
                AccountId::ZERO,
                PqKeyPolicy::first_slice(),
                index..index.saturating_add(1),
            )
            .map_err(|e| anyhow!("{e}"))?[0]
            .public_key)
    }

    /// What upstream's own signer derives for a range of Testnet keys.
    pub fn public_keys(&self, start: u32, count: u32) -> Result<Vec<[u8; 40]>> {
        (start..start + count)
            .map(|index| self.public_key(NetworkType::Test, index))
            .collect()
    }

    fn input_key(&self, network: NetworkType, input: &Input) -> Result<[u8; 40]> {
        match input.exported_key {
            Some(key) => Ok(key),
            None => self.public_key(network, input.key_index),
        }
    }

    /// What a Testnet output to this wallet's key commits to.
    pub fn commitment(&self, key_index: u32) -> Result<[u8; 32]> {
        key_commitment(&self.public_key(NetworkType::Test, key_index)?)
    }

    pub fn input(&self, key_index: u32) -> Result<Input> {
        Ok(Input {
            key_index,
            exported_key: None,
            origin: Some(self.origin(key_index)?),
            claimed_value: None,
            claimed_outpoint: None,
        })
    }

    /// The ordinary request: one coin, one transparent recipient, change back to
    /// the spent key.
    pub fn payment(&self) -> Result<Payment> {
        Ok(Payment {
            mainnet: false,
            inputs: vec![self.input(0)?],
            legacy_input: false,
            outputs: vec![
                Output {
                    to: Receiver::P2pkh,
                    value: Some(SEND_VALUE),
                    origin: None,
                },
                Output {
                    to: Receiver::PqTransparent(self.commitment(0)?),
                    value: None,
                    origin: Some(self.origin(0)?),
                },
            ],
            expiry_height: EXPIRY_HEIGHT,
        })
    }

    /// Funds the payment's coins and writes its unsigned PCZT.
    pub fn build(&self, payment: &Payment) -> Result<Unsigned> {
        let network = if payment.mainnet {
            NetworkType::Main
        } else {
            NetworkType::Test
        };
        let (mint, key) = (mint()?, legacy_key(1)?);
        let funding = self.fund(network, payment, &mint)?;
        let legacy_outputs = funding.transparent_bundle().map_or(0, |b| b.vout.len());

        let add = |remainder: u64| -> Result<Builder<Schedule, ()>> {
            let mut builder = builder(
                network,
                payment.outputs.iter().any(|o| o.to == Receiver::Ironwood),
            )
            .with_expiry_height(payment.expiry_height.into());
            if payment.legacy_input {
                builder
                    .add_transparent_p2pkh_input(
                        PublicKey::from_secret_key(&key),
                        OutPoint::new(*mint.txid().as_ref(), 1),
                        mint_output(&mint, 1)?,
                    )
                    .map_err(|e| anyhow!("{e}"))?;
            }
            for (position, input) in payment.inputs.iter().enumerate() {
                let coin = PqTxOut::new(
                    zatoshis(input.claimed_value.unwrap_or(COIN_VALUE))?,
                    ParameterSet::Bonsai,
                    key_commitment(&self.input_key(network, input)?)?,
                );
                let outpoint = match input.claimed_outpoint {
                    Some((txid, index)) => OutPoint::new(txid, index),
                    None => {
                        pq_outpoint(funding.txid(), legacy_outputs, position).context("outpoint")?
                    }
                };
                builder
                    .add_transparent_pq_input_external::<Infallible>(
                        &self.input_key(network, input)?,
                        outpoint,
                        coin,
                    )
                    .map_err(|e| anyhow!("{e:?}"))?;
            }
            for output in &payment.outputs {
                let value = zatoshis(output.value.unwrap_or(remainder))?;
                add_output(&mut builder, output.to, value)?;
            }
            Ok(builder)
        };
        let rule = FeeRule::standard();
        let fee = u64::from(add(1)?.get_fee(&rule).map_err(|e| anyhow!("{e:?}"))?);
        let available = payment
            .inputs
            .iter()
            .map(|input| input.claimed_value.unwrap_or(COIN_VALUE))
            .sum::<u64>()
            + if payment.legacy_input { FUNDS } else { 0 };
        let spent: u64 = payment.outputs.iter().filter_map(|o| o.value).sum();
        let remainder = available
            .checked_sub(spent + fee)
            .context("payment exceeds its inputs")?;
        let mut parts = add(remainder)?
            .build_for_pczt(rand::rng(), &rule)
            .map_err(|e| anyhow!("{e:?}"))?
            .pczt_parts;
        if let Some(section) = parts.pq_transparent.as_mut() {
            for (built, input) in section.inputs_mut().iter_mut().zip(&payment.inputs) {
                if let Some(origin) = input.origin {
                    built.set_key_origin(origin.into());
                }
            }
            let paid = payment
                .outputs
                .iter()
                .filter(|o| matches!(o.to, Receiver::PqTransparent(_)));
            for (built, output) in section.outputs_mut().iter_mut().zip(paid) {
                if let Some(origin) = output.origin {
                    built.set_key_origin(origin.into());
                }
            }
        }
        Ok(Unsigned {
            pczt: envelope(parts)?.serialize(),
            funding: vec![transaction_bytes(&funding)?],
            fee,
            network,
        })
    }

    /// Pays each coin in one really signed v7 transaction.
    fn fund(
        &self,
        network: NetworkType,
        payment: &Payment,
        mint: &Transaction,
    ) -> Result<Transaction> {
        let key = legacy_key(1)?;
        let add = |remainder: u64| -> Result<Builder<Schedule, ()>> {
            let mut builder = builder(network, false).with_expiry_height(EXPIRY_HEIGHT.into());
            builder
                .add_transparent_p2pkh_input(
                    PublicKey::from_secret_key(&key),
                    OutPoint::new(*mint.txid().as_ref(), 0),
                    mint_output(mint, 0)?,
                )
                .map_err(|e| anyhow!("{e}"))?;
            for input in &payment.inputs {
                let to = Receiver::PqTransparent(key_commitment(&self.input_key(network, input)?)?);
                add_output(&mut builder, to, zatoshis(COIN_VALUE)?)?;
            }
            add_output(&mut builder, Receiver::P2pkh, zatoshis(remainder)?)?;
            Ok(builder)
        };
        let rule = FeeRule::standard();
        let fee = u64::from(add(1)?.get_fee(&rule).map_err(|e| anyhow!("{e:?}"))?);
        let remainder = FUNDS - fee - COIN_VALUE * payment.inputs.len() as u64;
        let parts = add(remainder)?
            .build_for_pczt(rand::rng(), &rule)
            .map_err(|e| anyhow!("{e:?}"))?
            .pczt_parts;
        let mut pczt = envelope(parts)?;
        let source = std::slice::from_ref(mint);
        pczt.sign_legacy(0, &key, source)
            .map_err(|e| anyhow!("{e:?}"))?;
        pczt.finalize()
            .and_then(|pczt| pczt.extract(source))
            .map_err(|e| anyhow!("{e:?}"))
    }

    /// Signs with this wallet's own seed, without any signer.
    pub fn sign_itself(&self, unsigned: &Unsigned) -> Result<Vec<u8>> {
        let mut signer = self.signer(unsigned.network)?;
        let keys = unsigned.parse()?;
        let indices: Vec<_> = keys
            .pq_transparent()
            .inputs()
            .iter()
            .map(|input| input.key_origin().map(KeyOrigin::key_index))
            .collect();
        unsigned.finish(|request| {
            let index = indices[request.pq_input()]
                .and_then(PqKeyIndex::new)
                .ok_or("no key origin")?;
            let signatures = signer
                .sign(&[PqSignRequest {
                    origin: PqKeyOrigin {
                        network: unsigned.network,
                        account: AccountId::ZERO,
                        policy: PqKeyPolicy::first_slice(),
                        scope: PqKeyScope::External,
                        index,
                    },
                    message: request.digest().to_vec(),
                    ctx: request.signing_context().to_vec(),
                }])
                .map_err(|_| "signing")?;
            Ok(Some(signatures[0].0.clone()))
        })
    }
}

impl Unsigned {
    fn parse(&self) -> Result<Pczt> {
        Pczt::parse(&self.pczt, &Schedule(self.network), TARGET_HEIGHT.into())
            .map_err(|e| anyhow!("{e:?}"))
    }

    /// Attaches returned signatures to the retained request. Upstream verifies
    /// each one, and verifies every final script against its funding output.
    pub fn complete(&self, signatures: &[(u32, &[u8])]) -> Result<Vec<u8>> {
        self.finish(|request| {
            let found = signatures
                .iter()
                .find(|(index, _)| *index as usize == request.pq_input());
            Ok(found.map(|(_, signature)| signature.to_vec()))
        })
    }

    fn finish(
        &self,
        sign: impl FnMut(
            &pq_primitives::transaction::builder::PqSigningRequest,
        ) -> Result<Option<Vec<u8>>, &'static str>,
    ) -> Result<Vec<u8>> {
        let funding = self
            .funding
            .iter()
            .map(|bytes| Ok(Transaction::read(bytes.as_slice(), BranchId::Nu8)?))
            .collect::<Result<Vec<_>>>()?;
        let mut pczt = self.parse()?;
        pczt.sign_bonsai(&funding, sign)
            .map_err(|e| anyhow!("{e:?}"))?;
        let transaction = pczt
            .finalize()
            .and_then(|pczt| pczt.extract(&funding))
            .map_err(|e| anyhow!("{e:?}"))?;
        transaction_bytes(&transaction)
    }
}

fn key_commitment(key: &[u8; 40]) -> Result<[u8; 32]> {
    single_key::commitment(ParameterSet::Bonsai, key).map_err(|e| anyhow!("{e}"))
}

fn zatoshis(value: u64) -> Result<Zatoshis> {
    Zatoshis::from_u64(value).map_err(|e| anyhow!("{e}"))
}

/// Public constant keys for transparent coins that no network holds.
fn legacy_key(byte: u8) -> Result<SecretKey> {
    SecretKey::from_secret_bytes([byte; 32]).map_err(|e| anyhow!("{e}"))
}

fn legacy_address(byte: u8) -> Result<TransparentAddress> {
    Ok(TransparentAddress::from_pubkey(
        &PublicKey::from_secret_key(&legacy_key(byte)?),
    ))
}

/// A synthetic transaction holding two transparent coins.
fn mint() -> Result<Transaction> {
    let script = legacy_address(1)?.script();
    let vout = (0..2)
        .map(|_| Ok(TxOut::new(zatoshis(FUNDS)?, script.clone().into())))
        .collect::<Result<_>>()?;
    Ok(TransactionData::<Authorized>::from_parts(
        TxVersion::V5,
        BranchId::Nu5,
        0,
        0.into(),
        Some(bundle::Bundle {
            vin: vec![],
            vout,
            authorization: bundle::Authorized,
        }),
        None,
        None,
        None,
    )
    .freeze()?)
}

fn mint_output(mint: &Transaction, index: usize) -> Result<TxOut> {
    let bundle = mint.transparent_bundle().context("mint")?;
    bundle.vout.get(index).cloned().context("mint output")
}

fn builder(network: NetworkType, ironwood: bool) -> Builder<Schedule, ()> {
    Builder::new(
        Schedule(network),
        TARGET_HEIGHT.into(),
        BuildConfig::Standard {
            sapling_anchor: None,
            orchard_anchor: None,
            ironwood_anchor: ironwood.then(pq_orchard::Anchor::empty_tree),
            orchard_padding: BundlePadding::DEFAULT,
            ironwood_padding: BundlePadding::DEFAULT,
        },
    )
}

fn add_output(builder: &mut Builder<Schedule, ()>, to: Receiver, value: Zatoshis) -> Result<()> {
    match to {
        Receiver::P2pkh => builder
            .add_transparent_output(&legacy_address(2)?, value)
            .map_err(|e| anyhow!("{e}")),
        Receiver::P2sh => builder
            .add_transparent_output(&TransparentAddress::ScriptHash([3; 20]), value)
            .map_err(|e| anyhow!("{e}")),
        Receiver::PqTransparent(commitment) => builder
            .add_transparent_pq_output::<Infallible>(ParameterSet::Bonsai, &commitment, value)
            .map_err(|e| anyhow!("{e:?}")),
        Receiver::Ironwood => {
            use pq_orchard::keys::{Diversifier, FullViewingKey, Scope, SpendingKey};
            let key = SpendingKey::from_bytes([7; 32]).into_option();
            let key = FullViewingKey::from(&key.context("spending key")?);
            let address = key.address(Diversifier::from_bytes([0; 11]), Scope::External);
            builder
                .add_ironwood_output::<Infallible>(None, address, value, MemoBytes::empty())
                .map_err(|e| anyhow!("{e:?}"))
        }
    }
}

fn envelope(parts: PcztParts<Schedule>) -> Result<Pczt> {
    Pczt::from_parts(parts, TARGET_HEIGHT.into()).map_err(|e| anyhow!("{e:?}"))
}

fn transaction_bytes(transaction: &Transaction) -> Result<Vec<u8>> {
    let mut bytes = Vec::new();
    transaction.write(&mut bytes)?;
    ensure!(!bytes.is_empty(), "empty transaction");
    Ok(bytes)
}
