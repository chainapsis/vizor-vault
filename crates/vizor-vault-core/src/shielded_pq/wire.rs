//! HWKS v14 as emitted by wallet-libraries pq_shielded/keystone.rs.
use super::{KeySwitchError as Error, Network, key_switch};
use orchard::{
    Address, Note, NoteVersion,
    hardware_wallet::{KEY_SWITCH_INPUTS, KEY_SWITCH_ORCHARD_INPUTS, KEY_SWITCH_OUTPUTS},
    note::{RandomSeed, Rho},
    value::NoteValue,
};
use zcash_address::unified::{Address as UnifiedAddress, Container, Encoding, Receiver};
use zcash_primitives::transaction::v7::{BundleId, BundleType, Envelope};
use zcash_protocol::consensus::NetworkType;
use zcash_protocol::{consensus::BranchId, memo::MemoBytes, value::Zatoshis};

pub const MAX_REQUEST_BYTES: usize = vizor_vault_protocol::MAX_HWKS_BYTES;
pub(super) const IRON: BundleId = BundleId::IRONWOOD_JOINSPLIT;
pub(super) const OLD: BundleId = BundleId::ORCHARD_KEY_SWITCH;
pub(super) const TAG: u8 = 3;

pub(super) struct Reader<'a>(pub &'a [u8]);

impl<'a> Reader<'a> {
    pub fn take(&mut self, n: usize) -> Result<&'a [u8], Error> {
        self.0.split_off(..n).ok_or(Error::InvalidWire)
    }

    pub fn array<const N: usize>(&mut self) -> Result<[u8; N], Error> {
        self.take(N)?.try_into().map_err(|_| Error::InvalidWire)
    }

    pub fn byte(&mut self) -> Result<u8, Error> {
        Ok(self.array::<1>()?[0])
    }

    pub fn end(self) -> Result<(), Error> {
        if self.0.is_empty() {
            Ok(())
        } else {
            Err(Error::InvalidWire)
        }
    }

    pub(super) fn prefixed(&mut self) -> Result<&'a [u8], Error> {
        let n = u32::from_le_bytes(self.array()?) as usize;
        self.take(n)
    }

    fn recipient(&mut self) -> Result<(Address, NoteValue), Error> {
        let to = Option::from(Address::from_raw_address_bytes(&self.array()?))
            .ok_or(Error::InvalidWire)?;
        let value = u64::from_le_bytes(self.array()?);
        Zatoshis::from_u64(value).map_err(|_| Error::BalanceMismatch)?;
        Ok((to, NoteValue::from_raw(value)))
    }

    pub(super) fn inputs<const N: usize>(
        &mut self,
        version: NoteVersion,
    ) -> Result<[Note; N], Error> {
        let mut notes = Vec::with_capacity(N);
        for _ in 0..N {
            let (to, value) = self.recipient()?;
            let rho = Option::from(Rho::from_bytes(&self.array()?)).ok_or(Error::InvalidInput)?;
            let seed = Option::from(RandomSeed::from_bytes(self.array()?, &rho))
                .ok_or(Error::InvalidInput)?;
            notes.push(
                Option::from(Note::from_parts(to, value, rho, seed, version))
                    .ok_or(Error::InvalidInput)?,
            );
        }
        notes.try_into().map_err(|_| Error::InvalidShape)
    }

    pub(super) fn output(&mut self, network: Network) -> Result<OpenOutput, Error> {
        let (to, value) = self.recipient()?;
        let seed = self.array()?;
        let bytes = self.prefixed()?;
        let memo = MemoBytes::from_bytes(bytes).map_err(|_| Error::InvalidWire)?;
        if memo.as_slice() != bytes {
            return Err(Error::InvalidWire);
        }
        Ok(OpenOutput {
            parts: (to, value, seed),
            memo,
            address: review_address(network, self.prefixed()?, to.to_raw_address_bytes())?,
        })
    }
}

fn review_address(network: Network, bytes: &[u8], to: [u8; 43]) -> Result<Option<String>, Error> {
    if bytes.is_empty() {
        return Ok(None);
    }
    if bytes.len() > crate::MAX_REVIEW_ADDRESS_BYTES {
        return Err(Error::HybridNotSupported);
    }
    let text = std::str::from_utf8(bytes).map_err(|_| Error::InvalidWire)?;
    let (chain, _, ua) = UnifiedAddress::decode(text).map_err(|_| Error::InvalidWire)?;
    let expected = match network {
        Network::Mainnet => return Err(Error::MainnetBlockedPendingAudit),
        Network::Testnet => NetworkType::Test,
        Network::Regtest => NetworkType::Regtest,
    };
    // A matching Orchard receiver cannot establish that a second, unknown
    // delivery scheme permits classical encryption.
    if ua.items().iter().any(|item| {
        !matches!(
            item,
            Receiver::Orchard(_) | Receiver::Sapling(_) | Receiver::P2pkh(_) | Receiver::P2sh(_)
        )
    }) {
        return Err(Error::HybridNotSupported);
    }
    if chain != expected
        || !ua.metadata_items().is_empty()
        || ua.encode(&chain) != text
        || !ua.contains_receiver(&Receiver::Orchard(to))
    {
        return Err(Error::OutputMismatch);
    }
    Ok(Some(text.to_owned()))
}

#[test]
fn orchard_receiver_does_not_mask_unsupported_r2_receivers() {
    use zcash_address::unified::{PqReceiver, Revision, Uitem};
    let to = [7; 43];
    for extra in [
        Receiver::Unknown {
            typecode: 0x05,
            data: vec![2; 32],
        },
        Receiver::PqTransparent(PqReceiver::from_bytes([1; 33])),
    ] {
        let ua = UnifiedAddress::try_from_items(
            Revision::R2,
            vec![Uitem::Data(Receiver::Orchard(to)), Uitem::Data(extra)],
        )
        .unwrap()
        .encode(&NetworkType::Test);
        assert_eq!(
            review_address(Network::Testnet, ua.as_bytes(), to),
            Err(Error::HybridNotSupported)
        );
    }
}

pub(super) struct OpenOutput {
    pub parts: (Address, NoteValue, [u8; 32]),
    pub memo: MemoBytes,
    pub address: Option<String>,
}

pub(super) struct Split {
    pub inputs: [Note; KEY_SWITCH_INPUTS],
    pub outputs: [OpenOutput; KEY_SWITCH_OUTPUTS],
}

pub(super) struct Request {
    pub id: [u8; 32],
    pub tx: Envelope,
    pub splits: Vec<Split>,
    pub spends: Vec<[Note; KEY_SWITCH_ORCHARD_INPUTS]>,
}

pub(super) fn envelope<'a>(
    bytes: &'a [u8],
    prefix: &[u8],
) -> Result<(Envelope, Reader<'a>), Error> {
    if bytes.len() > MAX_REQUEST_BYTES {
        return Err(Error::TooLarge);
    }
    let mut r = Reader(bytes.strip_prefix(prefix).ok_or(Error::InvalidWire)?);
    let mut encoded = r.prefixed()?;
    let tx = Envelope::read(&mut encoded).map_err(|_| Error::InvalidWire)?;
    Reader(encoded).end()?;
    Ok((tx, r))
}

pub(super) fn parse(bytes: &[u8], tip: u32, network: Network) -> Result<Request, Error> {
    let (tx, mut r) = envelope(bytes, b"HWKS\x0e\x03")?;
    let header = tx.header();
    let n = usize::from(r.byte()?);
    let old = tx.effect_bundle(BundleType::ORCHARD);
    let m = match old {
        Some(b) => usize::from(
            *b.data
                .first()
                .filter(|&&n| n != 0)
                .ok_or(Error::InvalidShape)?,
        ),
        None => 0,
    };
    key_switch::shape(
        header.consensus_branch_id == u32::from(BranchId::Nu9),
        header.expiry_height,
        tip,
        n,
        m,
    )?;
    let expected = old.map(|_| OLD).into_iter().chain([IRON]);
    if !tx
        .effect_bundles()
        .iter()
        .map(|b| b.bundle)
        .eq(expected.clone())
        || !tx.auth_bundles().iter().map(|b| b.bundle).eq(expected)
        || tx
            .value_pool_deltas()
            .iter()
            .any(|d| !matches!(d.bundle, IRON | BundleId::FEE) && !(d.bundle == OLD && m > 0))
    {
        return Err(Error::InvalidShape);
    }
    for auth in tx.auth_bundles() {
        // Anchors are authorizing data. The missing approval is a zero length.
        if (auth.bundle == OLD && auth.data.len() != 32)
            || (auth.bundle == IRON && auth.data.get(32..) != Some(&[0][..]))
        {
            return Err(Error::InvalidWire);
        }
    }
    let mut splits = Vec::with_capacity(n);
    for _ in 0..n {
        if r.array()? != [KEY_SWITCH_INPUTS as u8, KEY_SWITCH_OUTPUTS as u8] {
            return Err(Error::InvalidShape);
        }
        splits.push(Split {
            inputs: r.inputs(NoteVersion::V3)?,
            outputs: [r.output(network)?, r.output(network)?],
        });
    }
    if usize::from(r.byte()?) != m {
        return Err(Error::InvalidShape);
    }
    let mut spends = Vec::with_capacity(m);
    for _ in 0..m {
        spends.push(r.inputs(NoteVersion::V2)?);
    }
    r.end()?;
    // Bind confirmation to the exact bytes, even fields excluded from SigHash.
    let id = blake2b_simd::Params::new()
        .hash_length(32)
        .personal(b"VaultHWKSReview1")
        .hash(bytes)
        .as_bytes()
        .try_into()
        .expect("32-byte digest");
    Ok(Request {
        id,
        tx,
        splits,
        spends,
    })
}
