//! HWKS v16 as emitted by wallet-libraries pq_shielded/keystone.rs.
use super::{Account, KeySwitchError as Error, Network};
use orchard::{
    Address, Note, NoteVersion,
    bundle::commitments::OpaquePayloadHash,
    note::{RandomSeed, Rho},
    value::NoteValue,
};
use zcash_address::unified::{Address as UnifiedAddress, Container, Encoding, Receiver};
use zcash_primitives::transaction::v7::Header;
use zcash_protocol::{memo::MemoBytes, value::Zatoshis};
use zip32::Scope;

pub const MAX_REQUEST_BYTES: usize = vizor_vault_protocol::MAX_HWKS_BYTES;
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

    pub(super) fn output(
        &mut self,
        account: &Account,
        payment: bool,
    ) -> Result<OpenOutput<'a>, Error> {
        let value = u64::from_le_bytes(self.array()?);
        Zatoshis::from_u64(value).map_err(|_| Error::BalanceMismatch)?;
        let seed = self.array()?;
        let payload = OpaquePayloadHash::from_bytes(self.take(32)?).ok_or(Error::InvalidWire)?;
        let bytes = self.prefixed()?;
        let memo = MemoBytes::from_bytes(bytes).map_err(|_| Error::InvalidWire)?;
        if memo.as_slice() != bytes {
            return Err(Error::InvalidWire);
        }
        let kind = self.byte()?;
        let hybrid = matches!(kind, 3 | 4);
        if hybrid && (!payment || account.network == Network::Regtest) {
            return Err(Error::HybridNotSupported);
        }
        let (to, destination) = match kind {
            0 | 4 => (
                account.switched.address_at(0u32, Scope::Internal),
                Destination::Change,
            ),
            1 => {
                let (to, text) = review_address(account.network, self.prefixed()?)?;
                (to, Destination::Address(text))
            }
            2 => {
                if value != 0 {
                    return Err(Error::ExternalRecipient);
                }
                if memo != MemoBytes::empty() {
                    return Err(Error::NonEmptyMemo);
                }
                let to = Option::from(Address::from_raw_address_bytes(&self.array()?))
                    .ok_or(Error::InvalidWire)?;
                (to, Destination::Padding)
            }
            3 => {
                let text = std::str::from_utf8(self.prefixed()?).map_err(|_| Error::InvalidWire)?;
                let (network, receiver) =
                    crate::address_check::hybrid_receiver(text).ok_or(Error::HybridNotSupported)?;
                if network != account.network.network_type() {
                    return Err(Error::NetworkMismatch);
                }
                use crate::address_check::{ComponentState, hybrid_state};
                if matches!(
                    hybrid_state(&account.switched, &receiver),
                    ComponentState::OwnedChange | ComponentState::NotFoundInWindow
                ) {
                    return Err(Error::HybridNotSupported);
                }
                (*receiver.ironwood(), Destination::Address(text.to_owned()))
            }
            _ => return Err(Error::InvalidWire),
        };
        Ok(OpenOutput {
            parts: (to, NoteValue::from_raw(value), seed),
            memo,
            payload,
            destination,
            note_key: if hybrid {
                Some(self.take(32)?.try_into().map_err(|_| Error::InvalidWire)?)
            } else {
                None
            },
        })
    }
}

fn review_address(network: Network, bytes: &[u8]) -> Result<(Address, String), Error> {
    if bytes.len() > crate::MAX_REVIEW_ADDRESS_BYTES {
        return Err(Error::HybridNotSupported);
    }
    let text = std::str::from_utf8(bytes).map_err(|_| Error::InvalidWire)?;
    let (chain, _, ua) = UnifiedAddress::decode(text).map_err(|_| Error::InvalidWire)?;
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
    if chain != network.network_type() {
        return Err(Error::NetworkMismatch);
    }
    if !ua.metadata_items().is_empty() || ua.encode(&chain) != text {
        return Err(Error::OutputMismatch);
    }
    let to = ua
        .items()
        .into_iter()
        .find_map(|receiver| match receiver {
            Receiver::Orchard(raw) => Option::from(Address::from_raw_address_bytes(&raw)),
            _ => None,
        })
        .ok_or(Error::OutputMismatch)?;
    Ok((to, text.to_owned()))
}

#[test]
fn orchard_receiver_does_not_mask_unsupported_r2_receivers() {
    use zcash_address::unified::{PqReceiver, Revision, Uitem};
    use zcash_protocol::consensus::NetworkType;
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
            review_address(Network::Testnet, ua.as_bytes()),
            Err(Error::HybridNotSupported)
        );
    }
}

pub(super) struct OpenOutput<'a> {
    pub note_key: Option<&'a [u8; 32]>,
    pub parts: (Address, NoteValue, [u8; 32]),
    pub memo: MemoBytes,
    pub payload: OpaquePayloadHash,
    pub destination: Destination,
}

pub(super) enum Destination {
    Change,
    Address(String),
    Padding,
}

pub(super) struct Terms {
    pub header: Header,
    pub fee: u64,
    pub expected: [u8; 32],
    pub count: usize,
}

pub(super) fn start<'a>(bytes: &'a [u8], prefix: &[u8; 6]) -> Result<(Terms, Reader<'a>), Error> {
    if bytes.len() > MAX_REQUEST_BYTES {
        return Err(Error::TooLarge);
    }
    let mut r = Reader(bytes.strip_prefix(prefix).ok_or(Error::InvalidWire)?);
    let header = Header {
        consensus_branch_id: u32::from_le_bytes(r.array()?),
        expiry_height: u32::from_le_bytes(r.array()?),
    };
    let fee = u64::from_le_bytes(r.array()?);
    Zatoshis::from_u64(fee).map_err(|_| Error::BalanceMismatch)?;
    // Keystone omits the digest for an unpaired draft. Vault pairs via
    // AccountExport tag 25 and requires the wallet's digest before review.
    if r.byte()? != 1 {
        return Err(Error::InvalidWire);
    }
    let expected = r.array()?;
    let count = usize::from(r.byte()?);
    Ok((
        Terms {
            header,
            fee,
            expected,
            count,
        },
        r,
    ))
}
