use minicbor::{Decoder, Encoder};
use zeroize::Zeroize;

use crate::{AccountExport, Error, Message, PROTOCOL_VERSION};

pub const ACCOUNT_PAIRING_ENVELOPE_KIND: u8 = 9;
pub const MAX_ACCOUNT_PAIRING_ENVELOPE_BYTES: usize = 2 * 1024;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AccountPairingEnvelopeV1 {
    pub base_account: AccountExport,
}

impl AccountPairingEnvelopeV1 {
    pub fn new(base_account: AccountExport) -> Result<Self, Error> {
        let mut value = Self { base_account };
        if let Err(error) = value.validate() {
            value.base_account.canonical_ufvk.zeroize();
            #[cfg(test)]
            crate::record_ufvk_temp_cleanup(value.base_account.canonical_ufvk.is_empty());
            return Err(error);
        }
        Ok(value)
    }

    pub fn operation_context_commitment(&self) -> Result<crate::OperationContextCommitment, Error> {
        crate::compute_operation_context_commitment(self)
    }

    pub(crate) fn validate(&self) -> Result<(), Error> {
        let base = Message::AccountExport(self.base_account.clone()).encode_sensitive()?;
        let Message::AccountExport(_) = Message::decode(&base)? else {
            return Err(Error::CborShape);
        };
        Ok(())
    }
}

pub(crate) fn encode_pairing<W: minicbor::encode::Write>(
    encoder: &mut Encoder<W>,
    envelope: &AccountPairingEnvelopeV1,
) -> Result<(), Error> {
    let base = Message::AccountExport(envelope.base_account.clone()).encode_sensitive()?;
    encoder
        .array(3)
        .map_err(|_| Error::CborEncode)?
        .u8(PROTOCOL_VERSION)
        .map_err(|_| Error::CborEncode)?
        .u8(ACCOUNT_PAIRING_ENVELOPE_KIND)
        .map_err(|_| Error::CborEncode)?
        .bytes(&base)
        .map_err(|_| Error::CborEncode)?;
    Ok(())
}

pub(crate) fn decode_pairing(decoder: &mut Decoder<'_>) -> Result<AccountPairingEnvelopeV1, Error> {
    let base_bytes = decoder.bytes().map_err(|_| Error::CborDecode)?;
    let Message::AccountExport(base_account) = Message::decode(base_bytes)? else {
        return Err(Error::CborShape);
    };
    AccountPairingEnvelopeV1::new(base_account)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{AccountCapabilities, NetworkId, SeedFingerprint};

    fn account() -> AccountExport {
        AccountExport::new(
            NetworkId::Testnet,
            0,
            SeedFingerprint::new([3; 32]),
            "uviewtest1test-canonical-placeholder".to_owned(),
            AccountCapabilities::new(
                AccountCapabilities::LEGACY_ORDINARY_MASK
                    | AccountCapabilities::SIGN_SHARED_SPEND_V2,
            )
            .unwrap(),
        )
        .unwrap()
    }

    #[test]
    fn pairing_is_the_exact_three_item_envelope() {
        let value = AccountPairingEnvelopeV1::new(account()).unwrap();
        let bytes = Message::AccountPairingEnvelopeV1(Box::new(value.clone()))
            .encode()
            .unwrap();
        assert_eq!(bytes[0], 0x83);
        assert_eq!(
            Message::decode(&bytes).unwrap(),
            Message::AccountPairingEnvelopeV1(Box::new(value))
        );
    }

    #[test]
    fn prior_four_and_five_item_pairing_shapes_are_rejected() {
        let value = AccountPairingEnvelopeV1::new(account()).unwrap();
        let bytes = Message::AccountPairingEnvelopeV1(Box::new(value))
            .encode()
            .unwrap();
        for length in [4, 5] {
            let mut old = bytes.clone();
            old[0] = 0x80 | length;
            old.extend(std::iter::repeat_n(0xf6, length as usize - 3));
            assert!(matches!(Message::decode(&old), Err(Error::CborShape)));
        }
    }

    #[test]
    fn removed_context_request_and_response_kinds_are_rejected() {
        for kind in [10, 11] {
            assert_eq!(
                Message::decode(&[0x82, PROTOCOL_VERSION, kind]),
                Err(Error::UnsupportedMessageKind(kind)),
            );
        }
    }
}
