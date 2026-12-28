//! Wallet side of a post-quantum transparent request, for tests.
//!
//! It funds coins at post-quantum keys or at its own ordinary transparent keys,
//! writes the unsigned PCZT a wallet would export, and completes a transaction from
//! returned signatures. Like the upstream wallet it sends change back to the key it
//! spends from. Every field can be made wrong so that a signer can be shown to
//! refuse it.

pub mod linked_tex;

use std::{collections::BTreeMap, convert::Infallible, sync::Mutex};

use anyhow::{Context as _, Result, anyhow, ensure};
use orchard::{
    Address, Anchor, Note, Proof,
    keys::{Diversifier, FullViewingKey, SpendingKey},
    note::{NoteVersion, RandomSeed, Rho},
    tree::{MerkleHashOrchard, MerklePath},
    value::NoteValue,
};
use pczt::v3::Pczt;
use secp256k1::{PublicKey, SecretKey, ecdsa};
use secrecy::{ExposeSecret as _, SecretVec};
use transparent::{
    address::{Script, TransparentAddress},
    bundle::{self, OutPoint, TxIn, TxOut},
    keys::{AccountPrivKey, NonHardenedChildIndex, TransparentKeyScope},
    pczt as ordinary,
    pq::{ParameterSet, single_key},
    sighash::SIGHASH_ALL,
};
use vizor_vault_protocol::NetworkId;
use zakura_pq_keys::{
    PqKeyIndex, PqKeyOrigin, PqKeyPolicy, PqKeyScope, PqSignRequest, PqSigner as _, SeedPqSigner,
};
use zcash_primitives::transaction::{
    Authorized, Transaction, TransactionData, TxVersion,
    builder::{BuildConfig, Builder, BundlePadding, PcztParts},
    fees::zip317::FeeRule,
    pq::pczt::KeyOrigin,
    v7::{PqTxOut, pq_outpoint},
};
use zcash_protocol::{
    consensus::{
        BlockHeight, BranchId, MainNetwork, NetworkConstants, NetworkType, NetworkUpgrade,
        Parameters, TestNetwork,
    },
    memo::MemoBytes,
    value::Zatoshis,
};
use zip32::{AccountId, Scope, fingerprint::SeedFingerprint};

/// Where this wallet assumes NU8. Any height after NU7 works.
pub const TARGET_HEIGHT: u32 = 5_000_000;
pub const EXPIRY_HEIGHT: u32 = TARGET_HEIGHT + 100;
pub const COIN_VALUE: u64 = 1_500_000;
pub const SEND_VALUE: u64 = 500_000;
/// The rho of the shielded note that a payment may spend.
pub const NOTE_RHO: [u8; 32] = [2; 32];
const FUNDS: u64 = 40_000_000;
const HARDENED: u32 = 1 << 31;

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

/// A ZIP 374 key origin as it appears in the request, true or not. An output's origin
/// is recorded for `public_key`; an input's for the key its coin is paid to.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Origin {
    pub public_key: [u8; 40],
    pub seed_fingerprint: [u8; 32],
    pub coin_type: u32,
    pub account: u32,
    pub zip_number: u32,
    pub branch: u32,
    pub key_index: u32,
    pub scheme: u8,
    pub mode: u8,
}

impl From<Origin> for KeyOrigin {
    fn from(origin: Origin) -> Self {
        let path = if origin.zip_number == 48 {
            vec![
                origin.coin_type,
                origin.account,
                origin.branch,
                0,
                origin.key_index,
            ]
        } else {
            vec![
                origin.coin_type,
                origin.account,
                origin.branch,
                origin.key_index,
            ]
        };
        Self::new(
            origin.seed_fingerprint,
            origin.zip_number,
            path,
            origin.scheme,
            origin.mode,
        )
    }
}

#[derive(Clone, Debug)]
pub struct Input {
    /// Which funding transaction creates the coin.
    pub source: u32,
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

/// Where an ordinary coin's key comes from as it appears in the request, true or not.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Derivation {
    pub public_key: [u8; 33],
    pub seed_fingerprint: [u8; 32],
    pub path: Vec<u32>,
}

impl Derivation {
    fn parse(&self) -> Result<ordinary::Bip32Derivation> {
        ordinary::Bip32Derivation::parse(self.seed_fingerprint, self.path.clone())
            .map_err(|e| anyhow!("{e:?}"))
    }
}

/// An ordinary transparent coin.
#[derive(Clone, Debug)]
pub struct Coin {
    /// The scope and child of the key the coin is really paid to.
    pub key: (u32, u32),
    pub value: u64,
    pub derivations: Vec<Derivation>,
    /// Claims this value instead of the real one.
    pub claimed_value: Option<u64>,
    /// Claims this outpoint instead of the real one.
    pub claimed_outpoint: Option<([u8; 32], u32)>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Receiver {
    P2pkh,
    PublicKeyHash([u8; 20]),
    P2sh,
    PqTransparent([u8; 32]),
    /// Someone else's shielded address.
    Ironwood,
    IronwoodAddress([u8; 43]),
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
    pub inputs: Vec<Input>,
    pub coins: Vec<Coin>,
    pub outputs: Vec<Output>,
    /// Keys claimed for transparent outputs, each by its position among them.
    pub paths: Vec<(usize, Derivation)>,
    /// The memo of the last output, which is shielded, or empty for none.
    pub memo: Vec<u8>,
    /// Also spends a shielded note of this value, which a public key holds.
    pub note: Option<u64>,
    pub expiry_height: u32,
}

/// What the wallet exports and retains.
pub struct Unsigned {
    pub pczt: Vec<u8>,
    /// The same before the wallet signed the dummy spends of its Ironwood bundle.
    pub draft: Vec<u8>,
    pub funding: Vec<Vec<u8>>,
    pub fee: u64,
    network: NetworkType,
    /// What the wallet knows of its ordinary coins and never sends.
    mint: Transaction,
    coin_keys: Vec<(u32, u32)>,
}

pub struct PqWallet {
    network: NetworkType,
    seed: SecretVec<u8>,
    /// The public keys derived so far. Each one takes building its whole key tree.
    public_keys: Mutex<BTreeMap<u32, [u8; 40]>>,
}

impl PqWallet {
    /// The public entropy-zero BIP-39 vector. It holds no funds.
    pub fn public(passphrase: &str) -> Result<Self> {
        Self::public_on(NetworkId::Testnet, passphrase)
    }

    /// All keys and transaction construction use the same network.
    pub fn public_on(network: NetworkId, passphrase: &str) -> Result<Self> {
        let network = match network {
            NetworkId::Mainnet => NetworkType::Main,
            NetworkId::Testnet => NetworkType::Test,
        };
        let mnemonic = bip39::Mnemonic::from_entropy(&[0; 32]).map_err(|e| anyhow!("{e}"))?;
        Ok(Self {
            network,
            seed: SecretVec::new(mnemonic.to_seed_normalized(passphrase).to_vec()),
            public_keys: Mutex::default(),
        })
    }

    pub fn seed(&self) -> &[u8] {
        self.seed.expose_secret()
    }

    /// The origin of a key of this wallet: ZIP 333, account 0, external.
    pub fn origin(&self, key_index: u32) -> Result<Origin> {
        let policy = PqKeyPolicy::first_slice();
        Ok(Origin {
            public_key: self.public_key(key_index)?,
            seed_fingerprint: SeedFingerprint::from_seed(self.seed())
                .context("seed length")?
                .to_bytes(),
            coin_type: self.network.coin_type(),
            account: 0,
            zip_number: 333,
            branch: PqKeyScope::External.code().into(),
            key_index,
            scheme: policy.scheme.code(),
            mode: policy.profile.code(),
        })
    }

    fn signer(&self) -> Result<SeedPqSigner<'_>> {
        SeedPqSigner::new(&self.seed, &Schedule(self.network), TARGET_HEIGHT.into())
            .map_err(|e| anyhow!("{e}"))
    }

    fn public_key(&self, key_index: u32) -> Result<[u8; 40]> {
        let mut derived = self.public_keys.lock().unwrap();
        if let Some(key) = derived.get(&key_index) {
            return Ok(*key);
        }
        let index = PqKeyIndex::new(key_index).context("key index")?;
        let key = self
            .signer()?
            .keygen_public(
                AccountId::ZERO,
                PqKeyPolicy::first_slice(),
                index..index.saturating_add(1),
            )
            .map_err(|e| anyhow!("{e}"))?[0]
            .public_key;
        derived.insert(key_index, key);
        Ok(key)
    }

    /// What upstream's own signer derives for a range of keys.
    pub fn public_keys(&self, start: u32, count: u32) -> Result<Vec<[u8; 40]>> {
        (start..start + count)
            .map(|index| self.public_key(index))
            .collect()
    }

    fn input_key(&self, input: &Input) -> Result<[u8; 40]> {
        match input.exported_key {
            Some(key) => Ok(key),
            None => self.public_key(input.key_index),
        }
    }

    /// What an output to this wallet's key commits to.
    pub fn commitment(&self, key_index: u32) -> Result<[u8; 32]> {
        key_commitment(&self.public_key(key_index)?)
    }

    fn transparent_account(&self, network: NetworkType) -> Result<AccountPrivKey> {
        AccountPrivKey::from_seed(&Schedule(network), self.seed(), AccountId::ZERO)
            .map_err(|e| anyhow!("{e}"))
    }

    fn transparent_key(
        &self,
        network: NetworkType,
        (scope, child): (u32, u32),
    ) -> Result<SecretKey> {
        self.transparent_account(network)?
            .derive_secret_key(
                TransparentKeyScope::custom(scope).context("scope")?,
                NonHardenedChildIndex::from_index(child).context("child")?,
            )
            .map_err(|e| anyhow!("{e}"))
    }

    fn transparent_address(
        &self,
        network: NetworkType,
        key: (u32, u32),
    ) -> Result<TransparentAddress> {
        Ok(TransparentAddress::from_pubkey(
            &self.transparent_key(network, key)?.public_key(),
        ))
    }

    /// The account public key, as viewing data holds it.
    pub fn account_public_key(&self) -> Result<[u8; 65]> {
        self.transparent_account(self.network)?
            .to_account_pubkey()
            .serialize()
            .try_into()
            .map_err(|_| anyhow!("account public key"))
    }

    /// The wallet's own address at a scope and child.
    pub fn own_address(&self, scope: u32, child: u32) -> Result<Receiver> {
        match self.transparent_address(self.network, (scope, child))? {
            TransparentAddress::PublicKeyHash(hash) => Ok(Receiver::PublicKeyHash(hash)),
            TransparentAddress::ScriptHash(_) => Err(anyhow!("script address")),
        }
    }

    /// Where the wallet's own key at a scope and child comes from.
    pub fn derivation(&self, scope: u32, child: u32) -> Result<Derivation> {
        let key = self.transparent_key(self.network, (scope, child))?;
        Ok(Derivation {
            public_key: key.public_key().serialize(),
            seed_fingerprint: self.origin(0)?.seed_fingerprint,
            path: vec![
                44 | HARDENED,
                self.network.coin_type() | HARDENED,
                HARDENED,
                scope,
                child,
            ],
        })
    }

    fn orchard(&self) -> Result<FullViewingKey> {
        let key =
            SpendingKey::from_zip32_seed(self.seed(), self.network.coin_type(), AccountId::ZERO)
                .map_err(|e| anyhow!("{e:?}"))?;
        Ok(FullViewingKey::from(&key))
    }

    /// A note of this account at its first external address, with a made-up path.
    fn own_note(&self, value: u64) -> Result<(FullViewingKey, Note, MerklePath)> {
        let key = self.orchard()?;
        let rho = Rho::from_bytes(&NOTE_RHO).into_option().context("rho")?;
        let seed = RandomSeed::from_bytes([3; 32], &rho).into_option();
        let note = Note::from_parts(
            key.address_at(0u32, Scope::External),
            NoteValue::from_raw(value),
            rho,
            seed.context("random seed")?,
            NoteVersion::V3,
        );
        let node = MerkleHashOrchard::from_bytes(&[0; 32]).into_option();
        Ok((
            key,
            note.into_option().context("note")?,
            MerklePath::from_parts(0, [node.context("node")?; 32]),
        ))
    }

    /// Signs this account's unsigned Ironwood spends as an ordinary round signer does,
    /// each over its own digest, and returns each signature by action index.
    pub fn sign_own_ironwood(&self, pczt: &[u8]) -> Result<Vec<(u32, [u8; 64])>> {
        let mut parsed = Pczt::parse(pczt, &Schedule(self.network), TARGET_HEIGHT.into())
            .map_err(|e| anyhow!("{e:?}"))?;
        let unsigned: Vec<bool> = parsed
            .ironwood_bundle()
            .map_err(|e| anyhow!("{e:?}"))?
            .context("Ironwood bundle")?
            .actions()
            .iter()
            .map(|action| action.spend().spend_auth_sig().is_none())
            .collect();
        let key =
            SpendingKey::from_zip32_seed(self.seed(), self.network.coin_type(), AccountId::ZERO)
                .map_err(|e| anyhow!("{e:?}"))?;
        parsed
            .sign_ironwood(&orchard::keys::SpendAuthorizingKey::from(&key))
            .map_err(|e| anyhow!("{e:?}"))?;
        let signed = parsed
            .ironwood_bundle()
            .map_err(|e| anyhow!("{e:?}"))?
            .context("Ironwood bundle")?;
        Ok(signed
            .actions()
            .iter()
            .zip(unsigned)
            .enumerate()
            .filter(|(_, (_, unsigned))| *unsigned)
            .filter_map(|(index, (action, _))| {
                let signature = action.spend().spend_auth_sig().as_ref()?;
                Some((index as u32, signature.into()))
            })
            .collect())
    }

    /// The account's Orchard viewing key, as viewing data holds it.
    pub fn orchard_viewing_key(&self) -> Result<[u8; 96]> {
        Ok(self.orchard()?.to_bytes())
    }

    /// The wallet's own shielded address at an index. The NU8 crates are built without
    /// indexed addresses, so the others derive it from the same viewing key.
    pub fn own_shielded(&self, scope: Scope, index: u32) -> Result<Receiver> {
        let key = orchard::keys::FullViewingKey::from_bytes(&self.orchard_viewing_key()?)
            .context("viewing key")?;
        let address = key.address_at(index, scope);
        Ok(Receiver::IronwoodAddress(address.to_raw_address_bytes()))
    }

    /// What a scan of this transaction finds for the wallet: each note's address, value
    /// and memo.
    pub fn received(&self, transaction: &[u8]) -> Result<Vec<(Receiver, u64, [u8; 512])>> {
        let transaction = Transaction::read(transaction, BranchId::Nu8)?;
        let bundle = transaction.ironwood_bundle().context("Ironwood bundle")?;
        let key = self.orchard()?;
        let keys = [Scope::External, Scope::Internal].map(|scope| key.to_ivk(scope));
        Ok((0..bundle.actions().len())
            .flat_map(|index| keys.iter().map(move |key| (index, key)))
            .filter_map(|(index, key)| bundle.decrypt_output_with_key(index, key))
            .map(|(note, address, memo)| {
                let address = Receiver::IronwoodAddress(address.to_raw_address_bytes());
                (address, note.value().inner(), memo)
            })
            .collect())
    }

    /// An ordinary coin at one of the wallet's own keys.
    pub fn coin(&self, scope: u32, child: u32) -> Result<Coin> {
        Ok(Coin {
            key: (scope, child),
            value: COIN_VALUE,
            derivations: vec![self.derivation(scope, child)?],
            claimed_value: None,
            claimed_outpoint: None,
        })
    }

    /// The ordinary move-in: coins at the first external keys, all of their value to
    /// the first post-quantum key.
    pub fn move_in(&self, coins: u32) -> Result<Payment> {
        Ok(Payment {
            inputs: vec![],
            coins: (0..coins)
                .map(|child| self.coin(0, child))
                .collect::<Result<_>>()?,
            outputs: vec![Output {
                to: Receiver::PqTransparent(self.commitment(0)?),
                value: None,
                origin: Some(self.origin(0)?),
            }],
            paths: vec![],
            memo: vec![],
            note: None,
            expiry_height: EXPIRY_HEIGHT,
        })
    }

    pub fn input(&self, key_index: u32) -> Result<Input> {
        Ok(Input {
            source: 0,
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
            inputs: vec![self.input(0)?],
            coins: vec![],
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
            paths: vec![],
            memo: vec![],
            note: None,
            expiry_height: EXPIRY_HEIGHT,
        })
    }

    /// One coin, all of its value to the wallet's own transparent address.
    pub fn move_out(&self, scope: u32, child: u32) -> Result<Payment> {
        Ok(Payment {
            outputs: vec![Output {
                to: self.own_address(scope, child)?,
                value: None,
                origin: None,
            }],
            paths: vec![(0, self.derivation(scope, child)?)],
            ..self.payment()?
        })
    }

    /// One coin, all of its value to the wallet's first internal shielded address. This
    /// is what the wallet's own shielding does.
    pub fn shield(&self) -> Result<Payment> {
        Ok(Payment {
            outputs: vec![Output {
                to: self.own_shielded(Scope::Internal, 0)?,
                value: None,
                origin: None,
            }],
            ..self.payment()?
        })
    }

    /// An R2 address with a second receiver for external Ironwood payments.
    pub fn ironwood_recipient(&self) -> Result<String> {
        use zcash_address::unified::{Address, Encoding, Receiver, Revision, Uitem};
        Address::try_from_items(
            Revision::R2,
            vec![
                Uitem::Data(Receiver::Orchard(
                    public_shielded_address()?.to_raw_address_bytes(),
                )),
                Uitem::Data(Receiver::P2pkh([5; 20])),
            ],
        )
        .map(|ua| ua.encode(&self.network))
        .map_err(|e| anyhow!("{e:?}"))
    }

    /// Funds the payment's coins and writes its unsigned PCZT.
    pub fn build(&self, payment: &Payment) -> Result<Unsigned> {
        self.build_with_rule(payment, &FeeRule::standard(), None)
    }

    /// Attaches a user-entered address to the first ordinary output.
    pub fn build_with_transparent_address(
        &self,
        payment: &Payment,
        address: String,
    ) -> Result<Unsigned> {
        self.build_with_rule(payment, &FeeRule::standard(), Some(address))
    }

    /// Builds valid commitments at an explicit fee for fee-warning boundary tests.
    pub fn build_with_fee(&self, payment: &Payment, fee: u64) -> Result<Unsigned> {
        self.build_with_rule(
            payment,
            &zcash_primitives::transaction::fees::fixed::FeeRule::non_standard(zatoshis(fee)?),
            None,
        )
    }

    /// Builds a payment whose shielded note belongs to this wallet's own account
    /// instead of the public key, so the account can sign its spend.
    ///
    /// The request leaves out the account's viewing key, as the wallet's does.
    pub fn build_spending_own_note(&self, payment: &Payment) -> Result<Unsigned> {
        let mut unsigned = self.build_with_note_owner(payment, &FeeRule::standard(), None, true)?;
        unsigned.pczt = self.without_viewing_key(&unsigned.pczt)?;
        Ok(unsigned)
    }

    /// A version 3 PCZT without this account's viewing key. Padding keeps its own random
    /// keys. Upstream has no redactor for this version.
    pub fn without_viewing_key(&self, pczt: &[u8]) -> Result<Vec<u8>> {
        let mut stated = vec![1];
        stated.extend(self.orchard_viewing_key()?);
        let mut copy = Vec::with_capacity(pczt.len());
        let mut rest = pczt;
        while let Some(at) = rest.windows(stated.len()).position(|field| field == stated) {
            copy.extend_from_slice(&rest[..at]);
            copy.push(0);
            rest = &rest[at + stated.len()..];
        }
        copy.extend_from_slice(rest);
        Ok(copy)
    }

    fn build_with_rule<FR: zcash_primitives::transaction::fees::FeeRule>(
        &self,
        payment: &Payment,
        rule: &FR,
        tex: Option<String>,
    ) -> Result<Unsigned>
    where
        FR::Error: std::fmt::Debug,
    {
        self.build_with_note_owner(payment, rule, tex, false)
    }

    fn build_with_note_owner<FR: zcash_primitives::transaction::fees::FeeRule>(
        &self,
        payment: &Payment,
        rule: &FR,
        tex: Option<String>,
        own_note: bool,
    ) -> Result<Unsigned>
    where
        FR::Error: std::fmt::Debug,
    {
        let network = self.network;
        let coins = payment
            .coins
            .iter()
            .map(|coin| Ok((self.transparent_address(network, coin.key)?, coin.value)))
            .collect::<Result<Vec<_>>>()?;
        let mint = mint(&coins)?;
        let mut funding: Vec<(u32, Transaction)> = Vec::new();
        for Input { source, .. } in &payment.inputs {
            if funding.iter().all(|(funded, _)| funded != source) {
                funding.push((*source, self.fund(network, payment, &mint, *source)?));
            }
        }

        let memo = if payment.memo.is_empty() {
            MemoBytes::empty()
        } else {
            MemoBytes::from_bytes(&payment.memo).map_err(|e| anyhow!("{e:?}"))?
        };
        let note = match (payment.note, own_note) {
            (Some(value), true) => Some(self.own_note(value)?),
            (Some(value), false) => Some(public_note(value)?),
            (None, _) => None,
        };
        let shields = payment
            .outputs
            .iter()
            .any(|output| matches!(output.to, Receiver::Ironwood | Receiver::IronwoodAddress(_)));
        let anchor = match &note {
            Some((_, note, path)) => Some(path.root(note.commitment().into())),
            None => shields.then(Anchor::empty_tree),
        };

        let add = |remainder: u64| -> Result<Builder<Schedule, ()>> {
            let mut builder =
                builder(network, anchor).with_expiry_height(payment.expiry_height.into());
            if tex.is_some() {
                // An ordinary transparent child alone does not select v7.
                builder
                    .propose_version::<Infallible>(TxVersion::V7)
                    .map_err(|e| anyhow!("{e:?}"))?;
            }
            if let Some((key, note, path)) = &note {
                builder
                    .add_ironwood_spend::<Infallible>(key.clone(), *note, path.clone())
                    .map_err(|e| anyhow!("{e:?}"))?;
            }
            for (position, coin) in payment.coins.iter().enumerate() {
                // The mint's first output funds post-quantum coins.
                let (txid, index) = coin
                    .claimed_outpoint
                    .unwrap_or((*mint.txid().as_ref(), position as u32 + 1));
                let script = self.transparent_address(network, coin.key)?.script();
                let value = zatoshis(coin.claimed_value.unwrap_or(coin.value))?;
                builder
                    .add_transparent_p2pkh_input(
                        self.transparent_key(network, coin.key)?.public_key(),
                        OutPoint::new(txid, index),
                        TxOut::new(value, script.into()),
                    )
                    .map_err(|e| anyhow!("{e}"))?;
            }
            for (position, input) in payment.inputs.iter().enumerate() {
                let coin = PqTxOut::new(
                    zatoshis(input.claimed_value.unwrap_or(COIN_VALUE))?,
                    ParameterSet::Bonsai,
                    key_commitment(&self.input_key(input)?)?,
                );
                let outpoint = match input.claimed_outpoint {
                    Some((txid, index)) => OutPoint::new(txid, index),
                    None => {
                        let (source, funding) = funding
                            .iter()
                            .find(|(source, _)| *source == input.source)
                            .context("funding")?;
                        let before = funding.transparent_bundle().map_or(0, |b| b.vout.len());
                        let position = payment.inputs[..position]
                            .iter()
                            .filter(|earlier| earlier.source == *source)
                            .count();
                        pq_outpoint(funding.txid(), before, position).context("outpoint")?
                    }
                };
                builder
                    .add_transparent_pq_input_external::<Infallible>(
                        &self.input_key(input)?,
                        outpoint,
                        coin,
                    )
                    .map_err(|e| anyhow!("{e:?}"))?;
            }
            for (position, output) in payment.outputs.iter().enumerate() {
                let value = zatoshis(output.value.unwrap_or(remainder))?;
                let last = position + 1 == payment.outputs.len();
                let memo = if last { &memo } else { &MemoBytes::empty() };
                add_output(&mut builder, output.to, value, memo)?;
            }
            Ok(builder)
        };
        let fee = u64::from(add(1)?.get_fee(rule).map_err(|e| anyhow!("{e:?}"))?);
        let available = payment
            .inputs
            .iter()
            .map(|input| input.claimed_value.unwrap_or(COIN_VALUE))
            .chain(
                payment
                    .coins
                    .iter()
                    .map(|coin| coin.claimed_value.unwrap_or(coin.value)),
            )
            .chain(payment.note)
            .sum::<u64>();
        let spent: u64 = payment.outputs.iter().filter_map(|o| o.value).sum();
        let remainder = available
            .checked_sub(spent + fee)
            .context("payment exceeds its inputs")?;
        let mut parts = add(remainder)?
            .build_for_pczt(rand::rng(), rule)
            .map_err(|e| anyhow!("{e:?}"))?
            .pczt_parts;
        // A finished PCZT cannot be edited, so derivations go into its parts.
        if payment
            .outputs
            .iter()
            .any(|o| matches!(o.to, Receiver::Ironwood))
        {
            let recipient = public_shielded_address()?;
            let address = self.ironwood_recipient()?;
            let bundle = parts.ironwood.as_mut().context("Ironwood output")?;
            for i in 0..bundle.actions().len() {
                if bundle.actions()[i].output().recipient().as_ref() == Some(&recipient) {
                    bundle
                        .update_with(|mut b| {
                            b.update_action_with(i, |mut action| {
                                action.set_output_user_address(address.clone());
                                Ok(())
                            })
                        })
                        .map_err(|e| anyhow!("{e:?}"))?;
                }
            }
        }
        if let Some(bundle) = parts.transparent.as_mut() {
            if let Some(address) = tex {
                bundle
                    .update_with(|mut b| {
                        b.update_output_with(0, |mut output| {
                            output.set_user_address(address);
                            Ok(())
                        })
                    })
                    .map_err(|e| anyhow!("{e:?}"))?;
            }
            for (position, coin) in payment.coins.iter().enumerate() {
                for derivation in &coin.derivations {
                    let parsed = derivation.parse()?;
                    bundle
                        .update_with(|mut bundle| {
                            bundle.update_input_with(position, |mut input| {
                                input.set_bip32_derivation(derivation.public_key, parsed);
                                Ok(())
                            })
                        })
                        .map_err(|e| anyhow!("{e:?}"))?;
                }
            }
            for (position, derivation) in &payment.paths {
                let parsed = derivation.parse()?;
                bundle
                    .update_with(|mut bundle| {
                        bundle.update_output_with(*position, |mut output| {
                            output.set_bip32_derivation(derivation.public_key, parsed);
                            Ok(())
                        })
                    })
                    .map_err(|e| anyhow!("{e:?}"))?;
            }
        }
        if let Some(section) = parts.pq_transparent.as_mut() {
            for (built, input) in section.inputs_mut().iter_mut().zip(&payment.inputs) {
                if let Some(origin) = input.origin {
                    built
                        .set_key_origin(&self.input_key(input)?, origin.into())
                        .map_err(|e| anyhow!("{e:?}"))?;
                }
            }
            let paid = payment
                .outputs
                .iter()
                .filter(|o| matches!(o.to, Receiver::PqTransparent(_)));
            for (built, output) in section.outputs_mut().iter_mut().zip(paid) {
                if let Some(origin) = output.origin {
                    built
                        .set_key_origin(&origin.public_key, origin.into())
                        .map_err(|e| anyhow!("{e:?}"))?;
                }
            }
        }
        let mut unsigned = Unsigned {
            pczt: vec![],
            draft: envelope(parts)?.serialize(),
            funding: funding
                .iter()
                .map(|(_, transaction)| transaction_bytes(transaction))
                .collect::<Result<_>>()?,
            fee,
            network,
            mint,
            coin_keys: payment.coins.iter().map(|coin| coin.key).collect(),
        };
        unsigned.pczt = match anchor {
            Some(_) => unsigned.finalize(&unsigned.draft)?,
            None => unsigned.draft.clone(),
        };
        Ok(unsigned)
    }

    /// A version 7 payment funded by a Sapling note of this account, with Ironwood
    /// change, as its IO-finalized PCZT version 3. No signer admits it.
    pub fn build_sapling_funded(&self, paid: &Output) -> Result<Vec<u8>> {
        const INPUT: u64 = 2_000_000;
        let network = self.network;
        let key = zcash_keys::keys::sapling::spending_key(
            self.seed(),
            network.coin_type(),
            AccountId::ZERO,
        )
        .to_diversifiable_full_viewing_key();
        let note = sapling::Note::from_parts(
            key.default_address().1,
            sapling::value::NoteValue::from_raw(INPUT),
            sapling::Rseed::AfterZip212([0x52; 32]),
        );
        let node = sapling::Node::from_bytes([0; 32]).into_option();
        let path = sapling::MerklePath::from_parts(
            vec![node.context("node")?; 32],
            incrementalmerkletree::Position::from(0),
        )
        .map_err(|()| anyhow!("Sapling path"))?;
        let anchor = path.root(sapling::Node::from_cmu(&note.cmu())).into();
        let change = self.shield()?.outputs[0].to;
        let paid_value = paid.value.context("paid value")?;
        let add = |remainder: u64| -> Result<Builder<Schedule, ()>> {
            let mut builder = Builder::new(
                Schedule(network),
                TARGET_HEIGHT.into(),
                BuildConfig::Standard {
                    sapling_anchor: Some(anchor),
                    orchard_anchor: None,
                    ironwood_anchor: Some(Anchor::empty_tree()),
                    orchard_padding: BundlePadding::DEFAULT,
                    ironwood_padding: BundlePadding::DEFAULT,
                },
            )
            .with_expiry_height(EXPIRY_HEIGHT.into());
            builder
                .add_sapling_spend::<Infallible>(key.fvk().clone(), note.clone(), path.clone())
                .map_err(|e| anyhow!("{e:?}"))?;
            let memo = MemoBytes::empty();
            add_output(&mut builder, paid.to, zatoshis(paid_value)?, &memo)?;
            add_output(&mut builder, change, zatoshis(remainder)?, &memo)?;
            Ok(builder)
        };
        let fee = u64::from(
            add(1)?
                .get_fee(&FeeRule::standard())
                .map_err(|e| anyhow!("{e:?}"))?,
        );
        let remainder = INPUT
            .checked_sub(paid_value + fee)
            .context("payment exceeds its input")?;
        let mut parts = add(remainder)?
            .build_for_pczt(rand::rng(), &FeeRule::standard())
            .map_err(|e| anyhow!("{e:?}"))?
            .pczt_parts;
        if let (Some(section), Some(origin)) = (parts.pq_transparent.as_mut(), paid.origin) {
            for built in section.outputs_mut() {
                built
                    .set_key_origin(&origin.public_key, origin.into())
                    .map_err(|e| anyhow!("{e:?}"))?;
            }
        }
        let parse = |bytes: &[u8]| {
            Pczt::parse(bytes, &Schedule(network), TARGET_HEIGHT.into())
                .map_err(|e| anyhow!("{e:?}"))
        };
        let mut pczt = parse(&envelope(parts)?.serialize())?;
        pczt.finalize_io().map_err(|e| anyhow!("{e:?}"))?;
        let bytes = pczt.serialize();
        // The refusal must rest on a finalized request with a real Sapling spend.
        let finalized = parse(&bytes)?;
        ensure!(finalized.global().tx_modifiable() == 0, "IO finalization");
        finalized
            .sapling_sighash(0)
            .map_err(|e| anyhow!("Sapling spend: {e:?}"))?;
        Ok(bytes)
    }

    /// What upstream's own signer makes of the ordinary coins: its signatures, and
    /// the transaction it accepts them in.
    pub fn sign_coins_itself(&self, unsigned: &Unsigned) -> Result<(Vec<[u8; 64]>, Vec<u8>)> {
        ensure!(unsigned.network == self.network, "wrong wallet network");
        let keys = unsigned
            .coin_keys
            .iter()
            .map(|key| self.transparent_key(unsigned.network, *key))
            .collect::<Result<Vec<_>>>()?;
        let mut pczt = unsigned.parse()?;
        pczt.sign_legacy_batch(keys.iter().enumerate())
            .map_err(|e| anyhow!("{e:?}"))?;
        let signatures = pczt
            .transparent()
            .inputs()
            .iter()
            .map(|input| {
                let signed = input.partial_signatures().values().next();
                let (_, der) = signed.and_then(|s| s.split_last()).context("signature")?;
                Ok(ecdsa::Signature::from_der(der)?.serialize_compact())
            })
            .collect::<Result<_>>()?;
        Ok((signatures, unsigned.extract_coins(pczt)?))
    }

    /// Pays each coin of a source in one really signed v7 transaction.
    fn fund(
        &self,
        network: NetworkType,
        payment: &Payment,
        mint: &Transaction,
        source: u32,
    ) -> Result<Transaction> {
        let key = legacy_key(1)?;
        let coins: Vec<_> = payment
            .inputs
            .iter()
            .filter(|input| input.source == source)
            .collect();
        let add = |remainder: u64| -> Result<Builder<Schedule, ()>> {
            // The height makes each source's transaction a different one.
            let expiry = EXPIRY_HEIGHT + source;
            let mut builder = builder(network, None).with_expiry_height(expiry.into());
            let memo = MemoBytes::empty();
            builder
                .add_transparent_p2pkh_input(
                    PublicKey::from_secret_key(&key),
                    OutPoint::new(*mint.txid().as_ref(), 0),
                    mint_output(mint, 0)?,
                )
                .map_err(|e| anyhow!("{e}"))?;
            for input in &coins {
                let to = Receiver::PqTransparent(key_commitment(&self.input_key(input)?)?);
                add_output(&mut builder, to, zatoshis(COIN_VALUE)?, &memo)?;
            }
            add_output(&mut builder, Receiver::P2pkh, zatoshis(remainder)?, &memo)?;
            Ok(builder)
        };
        let rule = FeeRule::standard();
        let fee = u64::from(add(1)?.get_fee(&rule).map_err(|e| anyhow!("{e:?}"))?);
        let remainder = FUNDS - fee - COIN_VALUE * coins.len() as u64;
        let parts = add(remainder)?
            .build_for_pczt(rand::rng(), &rule)
            .map_err(|e| anyhow!("{e:?}"))?
            .pczt_parts;
        let mut pczt = envelope(parts)?;
        pczt.verify_spent_coins(std::slice::from_ref(mint))
            .map_err(|e| anyhow!("{e:?}"))?;
        pczt.sign_legacy(0, &key).map_err(|e| anyhow!("{e:?}"))?;
        pczt.finalize()
            .and_then(|pczt| pczt.extract())
            .map_err(|e| anyhow!("{e:?}"))
    }

    /// Signs with this wallet's own seed, without any signer.
    pub fn sign_itself(&self, unsigned: &Unsigned) -> Result<Vec<u8>> {
        self.sign_with_observer(unsigned, |_, _| Ok(()))
    }

    fn sign_with_observer(
        &self,
        unsigned: &Unsigned,
        mut observe: impl FnMut(usize, &[u8]) -> Result<(), &'static str>,
    ) -> Result<Vec<u8>> {
        ensure!(unsigned.network == self.network, "wrong wallet network");
        let mut signer = self.signer()?;
        let keys = unsigned.parse()?;
        let indices: Vec<_> = keys
            .pq_transparent()
            .inputs()
            .iter()
            .map(|input| {
                input
                    .key_origins()
                    .values()
                    .next()
                    .and_then(|origin| match origin.path() {
                        [_, _, _, index] => Some(*index),
                        _ => None,
                    })
            })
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
            observe(request.pq_input(), &signatures[0].0)?;
            Ok(Some(signatures[0].0.clone()))
        })
    }
}

impl Unsigned {
    fn parse(&self) -> Result<Pczt> {
        self.parse_bytes(&self.pczt)
    }

    fn parse_bytes(&self, bytes: &[u8]) -> Result<Pczt> {
        Pczt::parse(bytes, &Schedule(self.network), TARGET_HEIGHT.into())
            .map_err(|e| anyhow!("{e:?}"))
    }

    /// Signs the dummy spends of an Ironwood bundle, if there is one.
    pub fn finalize(&self, draft: &[u8]) -> Result<Vec<u8>> {
        let mut pczt = self.parse_bytes(draft)?;
        pczt.finalize_io().map_err(|e| anyhow!("{e:?}"))?;
        Ok(pczt.serialize())
    }

    /// Attaches zero bytes as the proof of an Ironwood bundle, if there is one. Upstream
    /// leaves the proof to a node but checks every signature.
    fn attach_proof(&self, pczt: Pczt) -> Result<Pczt> {
        if pczt.ironwood_sighash(0).is_err() {
            return Ok(pczt);
        }
        // The encoding ends with the absent proof and the 32-byte binding key.
        let bytes = pczt.serialize();
        let at = bytes.len() - 34;
        ensure!(bytes[at..at + 2] == [0, 1], "proof field");
        let proof = Some(vec![0u8; Proof::expected_proof_size(2)]);
        let proof = postcard::to_allocvec(&proof).map_err(|e| anyhow!("{e:?}"))?;
        self.parse_bytes(&[&bytes[..at], &proof, &bytes[at + 1..]].concat())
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

    /// Attaches returned signatures of ordinary coins. Upstream takes none into a
    /// finished PCZT, so this builds it again around them. Upstream verifies each one.
    pub fn complete_coins(&self, signatures: &[[u8; 64]]) -> Result<Vec<u8>> {
        let unsigned = self.parse()?;
        let bundle = unsigned.transparent();
        ensure!(signatures.len() == bundle.inputs().len(), "signature count");
        let inputs = bundle
            .inputs()
            .iter()
            .zip(signatures)
            .map(|(input, signature)| {
                let key = input.bip32_derivation().keys().next();
                let mut encoded = ecdsa::Signature::from_compact(signature)?
                    .serialize_der()
                    .to_vec();
                encoded.push(SIGHASH_ALL);
                ordinary::Input::parse(
                    *input.prevout_txid().as_ref(),
                    *input.prevout_index(),
                    *input.sequence(),
                    None,
                    None,
                    None,
                    input.value().into_u64(),
                    Script::from(input.script_pubkey()).0.0,
                    None,
                    BTreeMap::from([(*key.context("derivation")?, encoded)]),
                    SIGHASH_ALL,
                    BTreeMap::new(),
                    BTreeMap::new(),
                    BTreeMap::new(),
                    BTreeMap::new(),
                    BTreeMap::new(),
                    BTreeMap::new(),
                )
                .map_err(|e| anyhow!("{e:?}"))
            })
            .collect::<Result<Vec<_>>>()?;
        let outputs = bundle
            .outputs()
            .iter()
            .map(|output| {
                ordinary::Output::parse(
                    output.value().into_u64(),
                    Script::from(output.script_pubkey()).0.0,
                    None,
                    BTreeMap::new(),
                    None,
                    BTreeMap::new(),
                )
                .map_err(|e| anyhow!("{e:?}"))
            })
            .collect::<Result<Vec<_>>>()?;
        self.extract_coins(envelope(PcztParts {
            params: Schedule(self.network),
            version: TxVersion::V7,
            consensus_branch_id: BranchId::Nu8,
            lock_time: 0,
            expiry_height: unsigned.expiry_height(),
            fee: unsigned.fee().map_err(|e| anyhow!("{e:?}"))?,
            zip233_amount: Zatoshis::ZERO,
            transparent: Some(
                ordinary::Bundle::parse(inputs, outputs).map_err(|e| anyhow!("{e:?}"))?,
            ),
            sapling: None,
            orchard: None,
            ironwood: None,
            pq_transparent: Some(unsigned.pq_transparent().clone()),
        })?)
    }

    fn extract_coins(&self, signed: Pczt) -> Result<Vec<u8>> {
        signed
            .verify_spent_coins(std::slice::from_ref(&self.mint))
            .map_err(|e| anyhow!("{e:?}"))?;
        let transaction = signed
            .finalize()
            .and_then(|pczt| pczt.extract())
            .map_err(|e| anyhow!("{e:?}"))?;
        transaction_bytes(&transaction)
    }

    fn finish(
        &self,
        sign: impl FnMut(
            &zcash_primitives::transaction::builder::PqSigningRequest,
        ) -> Result<Option<Vec<u8>>, &'static str>,
    ) -> Result<Vec<u8>> {
        let funding = self
            .funding
            .iter()
            .map(|bytes| Ok(Transaction::read(bytes.as_slice(), BranchId::Nu8)?))
            .collect::<Result<Vec<_>>>()?;
        let mut pczt = self.attach_proof(self.parse()?)?;
        // Signing no longer reads the funding, so the wallet checks its coins first.
        pczt.verify_spent_coins(&funding)
            .map_err(|e| anyhow!("{e:?}"))?;
        pczt.sign_bonsai(sign).map_err(|e| anyhow!("{e:?}"))?;
        let transaction = pczt
            .finalize()
            .and_then(|pczt| pczt.extract())
            .map_err(|e| anyhow!("{e:?}"))?;
        transaction_bytes(&transaction)
    }
}

/// A transaction's ID, and the transaction without the signatures of its transparent and
/// post-quantum inputs.
pub fn without_signatures(transaction: &[u8]) -> Result<([u8; 32], Vec<u8>)> {
    let signed = Transaction::read(transaction, BranchId::Nu8)?;
    let transparent = signed.transparent_bundle().cloned().map(|mut bundle| {
        for input in &mut bundle.vin {
            *input = TxIn::from_parts(input.prevout().clone(), Script::default(), input.sequence());
        }
        bundle
    });
    let pq = signed.pq_parts().cloned();
    let unsigned = TransactionData::<Authorized>::from_parts_v7_with_pq(
        BranchId::Nu8,
        signed.lock_time(),
        signed.expiry_height(),
        transparent,
        signed.sapling_bundle().cloned(),
        signed.orchard_bundle().cloned(),
        signed.ironwood_bundle().cloned(),
        signed.v7_fields().context("v7 fields")?.clone(),
        pq.map(|parts| parts.map_script_sigs(|_| Script::default())),
    )
    .map_err(|e| anyhow!("{e:?}"))?
    .freeze()?;
    Ok((*signed.txid().as_ref(), transaction_bytes(&unsigned)?))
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

/// A synthetic transaction holding one coin to fund from, then each ordinary coin.
fn mint(coins: &[(TransparentAddress, u64)]) -> Result<Transaction> {
    let vout = std::iter::once(&(legacy_address(1)?, FUNDS))
        .chain(coins)
        .map(|(address, value)| Ok(TxOut::new(zatoshis(*value)?, address.script().into())))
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

/// The viewing key of a public constant key that no network pays.
fn public_viewing_key() -> Result<FullViewingKey> {
    let key = SpendingKey::from_bytes([7; 32]).into_option();
    Ok(FullViewingKey::from(&key.context("spending key")?))
}

fn public_shielded_address() -> Result<Address> {
    let diversifier = Diversifier::from_bytes([0; 11]);
    Ok(public_viewing_key()?.address(diversifier, Scope::External))
}

/// A shielded note of the public key, with a made-up path to it.
fn public_note(value: u64) -> Result<(FullViewingKey, Note, MerklePath)> {
    let rho = Rho::from_bytes(&NOTE_RHO).into_option().context("rho")?;
    let seed = RandomSeed::from_bytes([3; 32], &rho).into_option();
    let note = Note::from_parts(
        public_shielded_address()?,
        NoteValue::from_raw(value),
        rho,
        seed.context("random seed")?,
        NoteVersion::V3,
    );
    let node = MerkleHashOrchard::from_bytes(&[0; 32]).into_option();
    Ok((
        public_viewing_key()?,
        note.into_option().context("note")?,
        MerklePath::from_parts(0, [node.context("node")?; 32]),
    ))
}

fn builder(network: NetworkType, ironwood_anchor: Option<Anchor>) -> Builder<Schedule, ()> {
    Builder::new(
        Schedule(network),
        TARGET_HEIGHT.into(),
        BuildConfig::Standard {
            sapling_anchor: None,
            orchard_anchor: None,
            ironwood_anchor,
            orchard_padding: BundlePadding::DEFAULT,
            ironwood_padding: BundlePadding::DEFAULT,
        },
    )
}

fn add_output(
    builder: &mut Builder<Schedule, ()>,
    to: Receiver,
    value: Zatoshis,
    memo: &MemoBytes,
) -> Result<()> {
    match to {
        Receiver::P2pkh => builder
            .add_transparent_output(&legacy_address(2)?, value)
            .map_err(|e| anyhow!("{e}")),
        Receiver::PublicKeyHash(hash) => builder
            .add_transparent_output(&TransparentAddress::PublicKeyHash(hash), value)
            .map_err(|e| anyhow!("{e}")),
        Receiver::P2sh => builder
            .add_transparent_output(&TransparentAddress::ScriptHash([3; 20]), value)
            .map_err(|e| anyhow!("{e}")),
        Receiver::PqTransparent(commitment) => builder
            .add_transparent_pq_output::<Infallible>(ParameterSet::Bonsai, &commitment, value)
            .map_err(|e| anyhow!("{e:?}")),
        Receiver::Ironwood => {
            let raw = public_shielded_address()?.to_raw_address_bytes();
            add_output(builder, Receiver::IronwoodAddress(raw), value, memo)
        }
        Receiver::IronwoodAddress(raw) => {
            let address = Address::from_raw_address_bytes(&raw).into_option();
            let address = address.context("shielded address")?;
            builder
                .add_ironwood_output::<Infallible>(None, address, value, memo.clone())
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

/// Rebuild the public testnet vector used by the mobile 16-coin boundary test.
pub fn pq16_fixture() -> Result<(
    vizor_vault_protocol::signing_round::SigningRoundRequest,
    vizor_vault_protocol::signing_round::SigningRoundResponse,
    Unsigned,
)> {
    use vizor_vault_core::{
        signing_account::SigningAccountContext,
        signing_round_verification::{SigningRoundLimits, prepare_request},
        spend::SpendPolicy,
    };
    use vizor_vault_protocol::{
        ActionSignature, NetworkId, PoolId, RequestId, ReviewHash, SigningRequest,
        logical_manifest::LogicalOperationId, signing_round::*,
    };
    let network = NetworkId::Testnet;
    let wallet = PqWallet::public("")?;
    let export = crate::round_fixture::account_from_seed(network, wallet.seed())?;
    let account = export.account_commitment;
    let context = SigningAccountContext::from_account_export(&export)
        .map_err(|_| anyhow!("public account"))?;
    let mut payment = wallet.payment()?;
    payment.inputs = vec![wallet.input(0)?; 16];
    let unsigned = wallet.build(&payment)?;
    let child = SigningRequest::new(
        RequestId::new([0x51; 32]),
        network,
        account,
        unsigned.pczt.clone(),
    )?;
    let request = SigningRoundRequest::new(
        LogicalOperationId::new([0x52; 32]),
        network,
        account,
        vec![SigningRoundRequestChild::new(0, child)],
    )?;
    let policy =
        SpendPolicy::provisional_exact(network, vizor_vault_core::SupportedConsensusBranch::Nu8);
    let pending = prepare_request(
        &context,
        policy,
        request.clone(),
        SigningRoundLimits::for_signing_request().map_err(|_| anyhow!("limits"))?,
    )
    .map_err(|_| anyhow!("review 16 coins"))?;
    let mut signatures = Vec::new();
    wallet.sign_with_observer(&unsigned, |index, bytes| {
        signatures.push(ActionSignature {
            pool: PoolId::QuantumSafe,
            action_index: u32::try_from(index).map_err(|_| "index")?,
            signature: bytes.to_vec().into(),
        });
        Ok(())
    })?;
    let response = SigningRoundResponse::new_for_pending(
        &request,
        ReviewHash::new(*pending.review().binding().as_bytes()),
        vec![SigningRoundResponseItem::new(signatures)],
        Vec::new(),
        true,
    )?;
    pending
        .verify_response(&response.encode()?)
        .map_err(|_| anyhow!("verify 16 coins"))?;
    Ok((request, response, unsigned))
}
