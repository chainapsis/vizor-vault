//! Allocation-free structural pass before the upstream PCZT version 4 parser.
//!
//! A short `postcard` input can claim very long collections. Upstream's wire
//! types are private, so this reader walks the same fields in the same order
//! over borrowed bytes. It admits only the one shape this crate reviews; every
//! other collection, option and bundle must be absent.

use crate::PqError;

/// Transparent and post-quantum outputs together.
pub(crate) const MAX_OUTPUTS: usize = 16;
// Standard P2PKH and P2SH scripts are 25 and 23 bytes.
const MAX_SCRIPT_BYTES: usize = 25;
const MAX_USER_ADDRESS_BYTES: usize = 64;
// A one-byte push, a 40-byte Bonsai key and OP_CHECKPQSIG.
const SINGLE_KEY_BODY_BYTES: usize = 42;
const WIRE_TESTNET: u8 = 1;
const TESTNET_COIN_TYPE: u64 = 1;
// Version 3 had no key scope, so its bytes can name a different key.
const PCZT_VERSION: u32 = 4;
// The only key scope upstream derives.
const EXTERNAL_SCOPE: u8 = 0;

#[derive(Debug, PartialEq, Eq)]
pub(crate) struct Preflight {
    pub(crate) expiry_height: u64,
}

pub(crate) fn pczt(bytes: &[u8]) -> Result<Preflight, PqError> {
    let mut r = Reader { bytes };
    if r.take(4)? != b"PCZT" {
        return Err(PqError::Malformed);
    }
    if r.take(4)? != PCZT_VERSION.to_le_bytes() {
        return Err(PqError::Unsupported);
    }

    // Global.
    r.varint()?; // tx_version
    r.varint()?; // version_group_id
    r.varint()?; // consensus_branch_id
    if r.option()? {
        r.varint()?; // fallback_lock_time
    }
    let expiry_height = r.varint()?;
    let coin_type = r.varint()?;
    r.byte()?; // tx_modifiable
    r.absent_collection()?; // proprietary
    if r.byte()? != WIRE_TESTNET || coin_type != TESTNET_COIN_TYPE {
        return Err(PqError::WrongNetwork);
    }

    // Transparent bundle.
    r.absent_collection()?; // inputs
    let transparent_outputs = r.count(MAX_OUTPUTS)?;
    for _ in 0..transparent_outputs {
        r.varint()?; // value
        r.blob(MAX_SCRIPT_BYTES)?; // script_pubkey
        r.absent_option()?; // redeem_script
        r.absent_collection()?; // bip32_derivation
        if r.option()? {
            r.blob(MAX_USER_ADDRESS_BYTES)?; // user_address
        }
        r.absent_collection()?; // proprietary
    }

    // Post-quantum bundle.
    if r.varint()? != 1 {
        return Err(PqError::InputCount);
    }
    r.take(32)?; // prevout_txid
    r.varint()?; // prevout_index
    if r.option()? && r.varint()? != u64::from(u32::MAX) {
        return Err(PqError::Unsupported); // sequence
    }
    r.varint()?; // value
    r.take(2)?; // format, scheme
    r.take(32)?; // commitment
    if r.blob(SINGLE_KEY_BODY_BYTES)? != SINGLE_KEY_BODY_BYTES {
        return Err(PqError::Unsupported);
    }
    if !r.option()? {
        return Err(PqError::KeyOrigin);
    }
    r.key_origin()?;
    r.absent_option()?; // signature
    r.absent_option()?; // script_sig
    r.absent_collection()?; // proprietary
    let pq_outputs = r.count(MAX_OUTPUTS - transparent_outputs)?;
    for _ in 0..pq_outputs {
        r.varint()?; // value
        r.take(2)?; // format, scheme
        r.take(32)?; // commitment
        if r.option()? {
            r.key_origin()?;
        }
        r.absent_collection()?; // proprietary
    }
    if transparent_outputs + pq_outputs == 0 {
        return Err(PqError::Amounts);
    }

    r.absent_option()?; // Ironwood bundle
    if !r.bytes.is_empty() {
        return Err(PqError::Malformed);
    }
    Ok(Preflight { expiry_height })
}

struct Reader<'a> {
    bytes: &'a [u8],
}

impl<'a> Reader<'a> {
    fn take(&mut self, length: usize) -> Result<&'a [u8], PqError> {
        let (head, tail) = self
            .bytes
            .split_at_checked(length)
            .ok_or(PqError::Malformed)?;
        self.bytes = tail;
        Ok(head)
    }

    fn byte(&mut self) -> Result<u8, PqError> {
        self.take(1)?.first().copied().ok_or(PqError::Malformed)
    }

    fn varint(&mut self) -> Result<u64, PqError> {
        let mut value = 0u64;
        for shift in (0..64).step_by(7) {
            let byte = self.byte()?;
            let part = u64::from(byte & 0x7f);
            if shift == 63 && part > 1 {
                return Err(PqError::Malformed);
            }
            value |= part << shift;
            if byte & 0x80 == 0 {
                return Ok(value);
            }
        }
        Err(PqError::Malformed)
    }

    fn option(&mut self) -> Result<bool, PqError> {
        match self.byte()? {
            0 => Ok(false),
            1 => Ok(true),
            _ => Err(PqError::Malformed),
        }
    }

    fn absent_option(&mut self) -> Result<(), PqError> {
        if self.option()? {
            return Err(PqError::Unsupported);
        }
        Ok(())
    }

    fn absent_collection(&mut self) -> Result<(), PqError> {
        if self.varint()? != 0 {
            return Err(PqError::Unsupported);
        }
        Ok(())
    }

    fn count(&mut self, max: usize) -> Result<usize, PqError> {
        usize::try_from(self.varint()?)
            .ok()
            .filter(|count| *count <= max)
            .ok_or(PqError::ResourceLimit)
    }

    /// Skips a length-prefixed byte string and returns its length.
    fn blob(&mut self, max: usize) -> Result<usize, PqError> {
        let length = self.count(max)?;
        self.take(length)?;
        Ok(length)
    }

    fn key_origin(&mut self) -> Result<(), PqError> {
        self.take(32)?; // seed_fingerprint
        self.varint()?; // account
        if self.byte()? != EXTERNAL_SCOPE {
            return Err(PqError::KeyOrigin);
        }
        self.varint()?; // key_index
        self.take(2)?; // profile, derivation_version
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn claimed_lengths_are_refused_without_the_claimed_bytes() {
        let head = |tail: &[u8]| {
            // Global with no lock time, Testnet, no transparent inputs.
            let mut bytes = b"PCZT\x04\0\0\0".to_vec();
            bytes.extend([7, 1, 1, 0, 9, 1, 0, 0, WIRE_TESTNET, 0]);
            bytes.extend(tail);
            bytes
        };
        let huge = [0xff, 0xff, 0xff, 0xff, 0x0f];
        // Transparent outputs, then one output's script, then PQ inputs.
        assert_eq!(pczt(&head(&huge)), Err(PqError::ResourceLimit));
        let script = [&[1, 5][..], &huge].concat();
        assert_eq!(pczt(&head(&script)), Err(PqError::ResourceLimit));
        let inputs = [&[0][..], &huge].concat();
        assert_eq!(pczt(&head(&inputs)), Err(PqError::InputCount));
        assert_eq!(pczt(&head(&[17])), Err(PqError::ResourceLimit));
    }

    #[test]
    fn headers_and_overlong_integers_are_refused() {
        assert_eq!(pczt(b""), Err(PqError::Malformed));
        assert_eq!(pczt(b"PCZX\x04\0\0\0"), Err(PqError::Malformed));
        for version in [1u8, 2, 3, 5] {
            let bytes = [b"PCZT", &[version, 0, 0, 0][..]].concat();
            assert_eq!(pczt(&bytes), Err(PqError::Unsupported));
        }
        let overlong = [&b"PCZT\x04\0\0\0"[..], &[0xff; 10]].concat();
        assert_eq!(pczt(&overlong), Err(PqError::Malformed));
    }

    #[test]
    fn only_the_external_key_scope_is_read() {
        let origin = |scope| [&[7; 32][..], &[0, scope, 9, 0, 1]].concat();
        let read = |bytes: &[u8]| {
            let mut reader = Reader { bytes };
            reader.key_origin().map(|()| reader.bytes.len())
        };
        assert_eq!(read(&origin(EXTERNAL_SCOPE)), Ok(0));
        for scope in [1, 2, 0x80, 0xff] {
            assert_eq!(read(&origin(scope)), Err(PqError::KeyOrigin), "{scope}");
        }
    }
}
