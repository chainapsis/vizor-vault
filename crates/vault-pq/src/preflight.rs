//! Allocation-free structural pass before the upstream PCZT version 4 parser.
//!
//! A short `postcard` input can claim very long collections. Upstream's wire
//! types are private, so this reader walks the same fields in the same order
//! over borrowed bytes. It admits only the two shapes this crate reviews, which
//! differ in their inputs; every other collection, option and bundle must be absent.

use transparent::sighash::SIGHASH_ALL;
use vault_protocol::pq_transparent::MAX_PQ_TRANSPARENT_INPUTS;

use crate::PqError;

/// Transparent and post-quantum outputs together.
pub(crate) const MAX_OUTPUTS: usize = 16;
// Standard P2PKH and P2SH scripts are 25 and 23 bytes.
const MAX_SCRIPT_BYTES: usize = 25;
const P2PKH_SCRIPT_BYTES: usize = 25;
const PUBLIC_KEY_BYTES: usize = 33;
// m / purpose' / coin type' / account' / scope / child.
const BIP44_PATH_STEPS: u64 = 5;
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
    let transparent_inputs = r.count(MAX_PQ_TRANSPARENT_INPUTS)?;
    for _ in 0..transparent_inputs {
        r.transparent_input()?;
    }
    let transparent_outputs = r.count(MAX_OUTPUTS)?;
    for _ in 0..transparent_outputs {
        r.varint()?; // value
        r.blob(MAX_SCRIPT_BYTES)?; // script_pubkey
        r.absent_option()?; // redeem_script
        match r.varint()? {
            0 => (),
            // A move-in proves its change by its inputs instead.
            1 if transparent_inputs == 0 => r.bip32_derivation()?,
            _ => return Err(PqError::Unsupported),
        }
        if r.option()? {
            r.blob(MAX_USER_ADDRESS_BYTES)?; // user_address
        }
        r.absent_collection()?; // proprietary
    }

    // Post-quantum bundle. One request spends one kind of coin.
    match (transparent_inputs, r.varint()?) {
        (0, 1) => r.pq_input()?,
        (1.., 0) => (),
        _ => return Err(PqError::InputCount),
    }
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
    // Ordinary coins move to post-quantum keys, so at least one output pays one.
    if transparent_inputs > 0 && pq_outputs == 0 {
        return Err(PqError::Unsupported);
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

    fn final_sequence(&mut self) -> Result<(), PqError> {
        if self.option()? && self.varint()? != u64::from(u32::MAX) {
            return Err(PqError::Unsupported);
        }
        Ok(())
    }

    /// Skips one unsigned P2PKH coin and the one path of its key.
    fn transparent_input(&mut self) -> Result<(), PqError> {
        self.take(32)?; // prevout_txid
        self.varint()?; // prevout_index
        self.final_sequence()?;
        self.absent_option()?; // required_time_lock_time
        self.absent_option()?; // required_height_lock_time
        self.absent_option()?; // script_sig
        self.varint()?; // value
        if self.varint()? != P2PKH_SCRIPT_BYTES as u64 {
            return Err(PqError::Unsupported);
        }
        self.take(P2PKH_SCRIPT_BYTES)?; // script_pubkey
        self.absent_option()?; // redeem_script
        self.absent_collection()?; // partial_signatures
        if self.byte()? != SIGHASH_ALL {
            return Err(PqError::Unsupported);
        }
        if self.varint()? != 1 {
            return Err(PqError::KeyOrigin);
        }
        self.bip32_derivation()?;
        self.absent_collection()?; // ripemd160_preimages
        self.absent_collection()?; // sha256_preimages
        self.absent_collection()?; // hash160_preimages
        self.absent_collection()?; // hash256_preimages
        self.absent_collection() // proprietary
    }

    /// Skips a transparent key and its path.
    fn bip32_derivation(&mut self) -> Result<(), PqError> {
        self.take(PUBLIC_KEY_BYTES)?;
        self.take(32)?; // seed_fingerprint
        if self.varint()? != BIP44_PATH_STEPS {
            return Err(PqError::KeyOrigin);
        }
        for _ in 0..BIP44_PATH_STEPS {
            self.varint()?;
        }
        Ok(())
    }

    /// Skips one unsigned post-quantum coin.
    fn pq_input(&mut self) -> Result<(), PqError> {
        self.take(32)?; // prevout_txid
        self.varint()?; // prevout_index
        self.final_sequence()?;
        self.varint()?; // value
        self.take(2)?; // format, scheme
        self.take(32)?; // commitment
        if self.blob(SINGLE_KEY_BODY_BYTES)? != SINGLE_KEY_BODY_BYTES {
            return Err(PqError::Unsupported);
        }
        if !self.option()? {
            return Err(PqError::KeyOrigin);
        }
        self.key_origin()?;
        self.absent_option()?; // signature
        self.absent_option()?; // script_sig
        self.absent_collection() // proprietary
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

    const HUGE: [u8; 5] = [0xff, 0xff, 0xff, 0xff, 0x0f];

    /// A Testnet global with no lock time, then the rest of a PCZT.
    fn testnet(tail: &[u8]) -> Vec<u8> {
        let mut bytes = b"PCZT\x04\0\0\0".to_vec();
        bytes.extend([7, 1, 1, 0, 9, 1, 0, 0, WIRE_TESTNET]);
        bytes.extend(tail);
        bytes
    }

    #[test]
    fn claimed_lengths_are_refused_without_the_claimed_bytes() {
        // No transparent inputs.
        let head = |tail: &[u8]| testnet(&[&[0][..], tail].concat());
        let huge = HUGE;
        // Transparent outputs, then one output's script, then PQ inputs.
        assert_eq!(pczt(&head(&huge)), Err(PqError::ResourceLimit));
        let script = [&[1, 5][..], &huge].concat();
        assert_eq!(pczt(&head(&script)), Err(PqError::ResourceLimit));
        let inputs = [&[0][..], &huge].concat();
        assert_eq!(pczt(&head(&inputs)), Err(PqError::InputCount));
        assert_eq!(pczt(&head(&[17])), Err(PqError::ResourceLimit));
    }

    /// The fields of one ordinary input, in wire order.
    fn transparent_input() -> Vec<(&'static str, Vec<u8>)> {
        let absent = |name| (name, vec![0]);
        vec![
            ("outpoint", [&[7; 32][..], &[1]].concat()),
            absent("sequence"),
            absent("time lock"),
            absent("height lock"),
            absent("script_sig"),
            ("value", vec![9]),
            ("script length", vec![25]),
            ("script", vec![0x76; 25]),
            absent("redeem script"),
            absent("signatures"),
            ("sighash", vec![SIGHASH_ALL]),
            ("derivations", vec![1]),
            ("key and seed", vec![2; 65]),
            ("path length", vec![5]),
            ("path", vec![44, 1, 0, 0, 3]),
            absent("ripemd160"),
            absent("sha256"),
            absent("hash160"),
            absent("hash256"),
            absent("proprietary"),
        ]
    }

    fn bytes_of(fields: &[(&str, Vec<u8>)]) -> Vec<u8> {
        fields.iter().flat_map(|(_, bytes)| bytes.clone()).collect()
    }

    #[test]
    fn ordinary_inputs_are_walked_field_by_field() {
        let one = bytes_of(&transparent_input());
        // No transparent output, no PQ input, one unclaimed PQ output, no Ironwood.
        let rest = [&[0, 0, 1, 5][..], &[0; 34], &[0, 0, 0]].concat();
        let with = |count: usize| {
            let inputs = one.repeat(count);
            pczt(&testnet(&[&[count as u8][..], &inputs, &rest].concat()))
        };
        for count in [1, 20] {
            assert_eq!(with(count), Ok(Preflight { expiry_height: 9 }));
        }
        assert_eq!(with(21), Err(PqError::ResourceLimit));
        assert_eq!(with(0), Err(PqError::InputCount));

        // Each field claims a long collection, and none of its bytes follow.
        assert_eq!(pczt(&testnet(&HUGE)), Err(PqError::ResourceLimit));
        let unsupported = PqError::Unsupported;
        for (name, claim, expected) in [
            ("sequence", vec![1, 0], unsupported),
            ("time lock", vec![1], unsupported),
            ("height lock", vec![1], unsupported),
            ("script_sig", vec![1], unsupported),
            ("script length", HUGE.to_vec(), unsupported),
            ("script length", vec![23], unsupported),
            ("redeem script", vec![1], unsupported),
            ("signatures", HUGE.to_vec(), unsupported),
            ("sighash", vec![2], unsupported),
            ("sighash", vec![0x81], unsupported),
            ("derivations", vec![0], PqError::KeyOrigin),
            ("derivations", HUGE.to_vec(), PqError::KeyOrigin),
            ("path length", vec![4], PqError::KeyOrigin),
            ("path length", HUGE.to_vec(), PqError::KeyOrigin),
            ("ripemd160", HUGE.to_vec(), unsupported),
            ("sha256", HUGE.to_vec(), unsupported),
            ("hash160", HUGE.to_vec(), unsupported),
            ("hash256", HUGE.to_vec(), unsupported),
            ("proprietary", HUGE.to_vec(), unsupported),
        ] {
            let mut fields = transparent_input();
            let at = fields.iter().position(|(field, _)| *field == name).unwrap();
            fields.truncate(at);
            fields.push((name, claim));
            let bytes = [&[1][..], &bytes_of(&fields)].concat();
            assert_eq!(pczt(&testnet(&bytes)), Err(expected), "{name}");
        }
    }

    #[test]
    fn a_transparent_output_has_at_most_one_path() {
        // No PQ input follows, which is refused only once the output is read.
        let read = |inputs: &[u8], paths: &[u8]| {
            let output = [&[1, 5, 1, 0x51, 0][..], paths, &[0, 0]].concat();
            pczt(&testnet(&[inputs, &output, &[0]].concat())).map(|_| ())
        };
        let path = |steps: u8| [&[1][..], &[2; 65], &[steps], &[0; 5]].concat();
        for paths in [vec![0], path(5)] {
            assert_eq!(read(&[0], &paths), Err(PqError::InputCount));
        }
        for paths in [vec![2], HUGE.to_vec()] {
            assert_eq!(read(&[0], &paths), Err(PqError::Unsupported));
        }
        let long = [&[1][..], &[2; 65], &HUGE].concat();
        for paths in [path(4), path(6), long] {
            assert_eq!(read(&[0], &paths), Err(PqError::KeyOrigin));
        }
        // Not beside ordinary inputs.
        let input = [&[1][..], &bytes_of(&transparent_input())].concat();
        assert_eq!(read(&input, &path(5)), Err(PqError::Unsupported));
    }

    #[test]
    fn one_request_spends_one_kind_of_coin() {
        let one = bytes_of(&transparent_input());
        // An ordinary input, no transparent output, then this many PQ inputs.
        for pq_inputs in [vec![1], vec![2], HUGE.to_vec()] {
            let bytes = [&[1][..], &one, &[0], &pq_inputs].concat();
            assert_eq!(pczt(&testnet(&bytes)), Err(PqError::InputCount));
        }
        // An ordinary input and no PQ output.
        let bytes = [&[1][..], &one, &[0, 0, 0, 0]].concat();
        assert_eq!(pczt(&testnet(&bytes)), Err(PqError::Unsupported));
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
