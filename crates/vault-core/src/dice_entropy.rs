//! Bounded, native-only Coldcard-compatible dice entropy mixing.

use bip39::Mnemonic;
use sha2::{Digest as _, Sha256};
use zeroize::{Zeroize, Zeroizing};

use crate::{
    NetworkId,
    native_vault::{VaultDraft, VaultError, WORD_COUNT},
};

pub const MIN_DICE_ROLLS: usize = 50;
pub const MAX_DICE_ROLLS: usize = 256;

const COLDCARD_DICE_USER_DOMAIN: &[u8] = b"CC\x01D";
const COLDCARD_MASTER_DICE_DOMAIN: &[u8] = b"CC\x01SMD";

/// Owns one CSPRNG base and its physical-die inputs until the mix is consumed.
///
/// The raw base and roll sequence have no getter, serializer, `Clone`, or
/// `Debug` implementation. The word indices are the sole transient disclosure
/// of the pre-mix base and must remain inside a direct-native screen. This
/// owner never derives or retains a BIP39 seed or spending key.
pub struct DiceEntropyDraft {
    base: Zeroizing<[u8; 32]>,
    rolls: Zeroizing<[u8; MAX_DICE_ROLLS]>,
    roll_count: usize,
    face_counts: Zeroizing<[u16; 6]>,
    network: NetworkId,
}

impl DiceEntropyDraft {
    pub fn generate_for_network(network: NetworkId) -> Result<Self, VaultError> {
        let mut base = Zeroizing::new([0; 32]);
        getrandom::fill(base.as_mut()).map_err(|_| VaultError::EntropyUnavailable)?;
        Ok(Self::from_base(base, network))
    }

    fn from_base(base: Zeroizing<[u8; 32]>, network: NetworkId) -> Self {
        Self {
            base,
            rolls: Zeroizing::new([0; MAX_DICE_ROLLS]),
            roll_count: 0,
            face_counts: Zeroizing::new([0; 6]),
            network,
        }
    }

    pub fn base_word_indices(&self) -> Result<Zeroizing<[u16; WORD_COUNT]>, VaultError> {
        word_indices_from_entropy(self.base.as_slice())
    }

    pub fn roll_count(&self) -> usize {
        self.roll_count
    }

    pub fn append_roll(&mut self, face: u8) -> Result<usize, VaultError> {
        if !(1..=6).contains(&face) {
            return Err(VaultError::InvalidDiceRoll);
        }
        if self.roll_count >= MAX_DICE_ROLLS {
            return Err(VaultError::DiceRollLimit);
        }
        let face_index = (face - 1) as usize;
        let next_face_count = self.face_counts[face_index]
            .checked_add(1)
            .ok_or(VaultError::ArithmeticOverflow)?;
        let next_roll_count = self
            .roll_count
            .checked_add(1)
            .ok_or(VaultError::ArithmeticOverflow)?;

        self.rolls[self.roll_count] = b'0' + face;
        self.face_counts[face_index] = next_face_count;
        self.roll_count = next_roll_count;
        Ok(self.roll_count)
    }

    pub fn undo_roll(&mut self) -> Result<bool, VaultError> {
        if self.roll_count == 0 {
            return Ok(false);
        }
        let removed_index = self.roll_count - 1;
        let roll = self.rolls[removed_index];
        let face = roll
            .checked_sub(b'1')
            .filter(|face| *face < 6)
            .ok_or(VaultError::InvalidDiceRoll)? as usize;
        let next_face_count = self.face_counts[face]
            .checked_sub(1)
            .ok_or(VaultError::ArithmeticOverflow)?;
        self.rolls[removed_index].zeroize();
        self.face_counts[face] = next_face_count;
        self.roll_count = removed_index;
        Ok(true)
    }

    pub fn validate(&self) -> Result<(), VaultError> {
        let roll_count = self.roll_count;
        if roll_count < MIN_DICE_ROLLS {
            return Err(VaultError::InsufficientDiceRolls);
        }
        if roll_count > MAX_DICE_ROLLS {
            return Err(VaultError::DiceRollLimit);
        }
        let threshold = roll_count
            .checked_mul(3)
            .ok_or(VaultError::ArithmeticOverflow)?;
        for face_count in self.face_counts.iter().copied() {
            let scaled = usize::from(face_count)
                .checked_mul(10)
                .ok_or(VaultError::ArithmeticOverflow)?;
            if scaled > threshold {
                return Err(VaultError::BiasedDiceRolls);
            }
        }
        Ok(())
    }

    /// Consumes and clears the base and rolls after constructing the ordinary
    /// 24-word backup-confirmation draft.
    ///
    /// ```compile_fail
    /// # use vault_core::{NetworkId, dice_entropy::DiceEntropyDraft};
    /// let mut dice = DiceEntropyDraft::generate_for_network(NetworkId::Testnet).unwrap();
    /// for face in (1..=6).cycle().take(50) { dice.append_roll(face).unwrap(); }
    /// let _draft = dice.finish().unwrap();
    /// let _ = dice.roll_count(); // the secret owner was consumed
    /// ```
    pub fn finish(self) -> Result<VaultDraft, VaultError> {
        self.validate()?;

        let entropy = self.mixed_entropy();
        VaultDraft::from_entropy_for_network(entropy, self.network)
    }

    /// Consumes a heap-owned draft without moving its secret fields out of the
    /// allocation that held them while rolls were collected.
    pub fn finish_boxed(self: Box<Self>) -> Result<VaultDraft, VaultError> {
        self.finish_boxed_with(VaultDraft::from_entropy_for_network, |_| {})
    }

    fn finish_boxed_with(
        mut self: Box<Self>,
        build: impl FnOnce(Zeroizing<[u8; 32]>, NetworkId) -> Result<VaultDraft, VaultError>,
        before_deallocate: impl FnOnce(&Self),
    ) -> Result<VaultDraft, VaultError> {
        self.validate()?;

        let entropy = self.mixed_entropy();
        let result = build(entropy, self.network);
        self.clear_owned_inputs();
        before_deallocate(&self);
        drop(self);
        result
    }

    fn mixed_entropy(&self) -> Zeroizing<[u8; 32]> {
        let mut user = Sha256::new();
        user.update(COLDCARD_DICE_USER_DOMAIN);
        user.update(&self.rolls[..self.roll_count]);
        let user = Zeroizing::new(<[u8; 32]>::from(user.finalize()));

        let mut mix = Sha256::new();
        mix.update(COLDCARD_MASTER_DICE_DOMAIN);
        mix.update(self.base.as_slice());
        mix.update(user.as_slice());
        let first = Zeroizing::new(<[u8; 32]>::from(mix.finalize()));
        Zeroizing::new(<[u8; 32]>::from(Sha256::digest(first.as_slice())))
    }

    fn clear_owned_inputs(&mut self) {
        self.base.zeroize();
        self.rolls.zeroize();
        self.roll_count = 0;
        self.face_counts.zeroize();
    }
}

impl Drop for DiceEntropyDraft {
    fn drop(&mut self) {
        self.clear_owned_inputs();
    }
}

fn word_indices_from_entropy(entropy: &[u8]) -> Result<Zeroizing<[u16; WORD_COUNT]>, VaultError> {
    let mnemonic = Mnemonic::from_entropy(entropy).map_err(|_| VaultError::DerivationFailed)?;
    let mut words = Zeroizing::new([0; WORD_COUNT]);
    for (target, index) in words.iter_mut().zip(mnemonic.word_indices()) {
        *target = index as u16;
    }
    Ok(words)
}

#[cfg(test)]
mod tests {
    use super::*;
    use bip39::Language;

    fn decode_hex_32(value: &str) -> [u8; 32] {
        assert_eq!(value.len(), 64);
        let mut decoded = [0; 32];
        for (index, target) in decoded.iter_mut().enumerate() {
            *target = u8::from_str_radix(&value[index * 2..index * 2 + 2], 16).unwrap();
        }
        decoded
    }

    fn indices(phrase: &str) -> [u16; WORD_COUNT] {
        let mut result = [0; WORD_COUNT];
        let word_list = Language::English.word_list();
        for (target, word) in result.iter_mut().zip(phrase.split_ascii_whitespace()) {
            *target = word_list.binary_search(&word).unwrap() as u16;
        }
        result
    }

    fn draft(base: [u8; 32]) -> DiceEntropyDraft {
        DiceEntropyDraft::from_base(Zeroizing::new(base), NetworkId::Testnet)
    }

    fn append_ascii(target: &mut DiceEntropyDraft, rolls: &str) {
        for roll in rolls.bytes() {
            target.append_roll(roll - b'0').unwrap();
        }
    }

    #[test]
    fn published_coldcard_vectors_match_base_and_result_words() {
        let fixture: serde_json::Value = serde_json::from_slice(include_bytes!(
            "../../../fixtures/user-entropy/coldcard-vectors.json"
        ))
        .unwrap();
        for vector in fixture["vectors"].as_array().unwrap() {
            let mut dice = draft(decode_hex_32(vector["base_raw_hex"].as_str().unwrap()));
            assert_eq!(
                *dice.base_word_indices().unwrap(),
                indices(vector["base_bip39_words"].as_str().unwrap())
            );
            append_ascii(&mut dice, vector["rolls_ascii"].as_str().unwrap());
            assert_eq!(
                *dice.mixed_entropy(),
                decode_hex_32(vector["result_entropy_hex"].as_str().unwrap())
            );
            let result = dice.finish().unwrap();
            assert_eq!(
                *result.word_indices().unwrap(),
                indices(vector["result_bip39_words"].as_str().unwrap())
            );
        }
    }

    #[test]
    fn invalid_faces_and_minimum_are_closed() {
        let mut dice = draft([0; 32]);
        assert_eq!(dice.append_roll(0), Err(VaultError::InvalidDiceRoll));
        assert_eq!(dice.append_roll(7), Err(VaultError::InvalidDiceRoll));
        append_ascii(&mut dice, &"123456".repeat(8));
        dice.append_roll(1).unwrap();
        assert_eq!(dice.roll_count(), 49);
        assert_eq!(dice.validate(), Err(VaultError::InsufficientDiceRolls));
        dice.append_roll(2).unwrap();
        assert_eq!(dice.roll_count(), 50);
        assert_eq!(dice.validate(), Ok(()));
    }

    #[test]
    fn exact_thirty_percent_passes_and_more_is_rejected() {
        let mut exact = draft([0; 32]);
        append_ascii(
            &mut exact,
            &format!(
                "{}{}{}{}{}{}",
                "1".repeat(15),
                "2".repeat(7),
                "3".repeat(7),
                "4".repeat(7),
                "5".repeat(7),
                "6".repeat(7)
            ),
        );
        assert_eq!(exact.roll_count(), 50);
        assert_eq!(exact.validate(), Ok(()));

        exact.undo_roll().unwrap();
        exact.append_roll(1).unwrap();
        assert_eq!(exact.validate(), Err(VaultError::BiasedDiceRolls));
    }

    #[test]
    fn undo_then_append_is_equivalent_to_direct_input() {
        let rolls = "12345612345612345612345612345612345612345612345612";
        let mut direct = draft([7; 32]);
        append_ascii(&mut direct, rolls);
        let mut edited = draft([7; 32]);
        append_ascii(&mut edited, &rolls[..rolls.len() - 1]);
        edited.append_roll(6).unwrap();
        assert!(edited.undo_roll().unwrap());
        edited.append_roll(2).unwrap();
        assert!(!draft([0; 32]).undo_roll().unwrap());
        assert_eq!(
            *direct.finish().unwrap().word_indices().unwrap(),
            *edited.finish().unwrap().word_indices().unwrap()
        );
    }

    #[test]
    fn cap_is_atomic_and_fixed_buffer_has_no_reallocation() {
        assert!(std::mem::needs_drop::<DiceEntropyDraft>());
        let mut dice = draft([0; 32]);
        let buffer_address = dice.rolls.as_ptr();
        for face in (1..=6).cycle().take(MAX_DICE_ROLLS) {
            dice.append_roll(face).unwrap();
        }
        assert_eq!(dice.rolls.as_ptr(), buffer_address);
        assert_eq!(dice.roll_count(), MAX_DICE_ROLLS);
        assert_eq!(dice.append_roll(1), Err(VaultError::DiceRollLimit));
        assert_eq!(dice.roll_count(), MAX_DICE_ROLLS);
        assert_eq!(dice.validate(), Ok(()));
    }

    #[test]
    fn undo_and_cancel_clear_owned_buffers() {
        let mut dice = draft([9; 32]);
        append_ascii(&mut dice, "123456");
        assert!(dice.undo_roll().unwrap());
        assert_eq!(dice.roll_count, 5);
        assert_eq!(dice.rolls[5], 0);
        assert!(dice.rolls[6..].iter().all(|byte| *byte == 0));

        dice.clear_owned_inputs();
        assert_eq!(*dice.base, [0; 32]);
        assert_eq!(*dice.rolls, [0; MAX_DICE_ROLLS]);
        assert_eq!(dice.roll_count, 0);
        assert_eq!(*dice.face_counts, [0; 6]);
    }

    #[test]
    fn mixed_draft_reuses_normal_restore_and_confirmation() {
        let rolls = "12345612345612345612345612345612345612345612345612";
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let mut dice = draft([9; 32]);
            dice.network = network;
            append_ascii(&mut dice, rolls);
            let mut created_draft = dice.finish().unwrap();
            let words = created_draft.word_indices().unwrap();
            let answers = Zeroizing::new(
                created_draft
                    .confirmation_positions()
                    .map(|position| words[position as usize]),
            );
            created_draft
                .check_confirmation(answers.as_slice())
                .unwrap();
            let created = created_draft.confirm(answers.as_slice()).unwrap();

            let restored_draft =
                VaultDraft::restore_for_network(words.as_slice(), network).unwrap();
            let restored_answers = Zeroizing::new(
                restored_draft
                    .confirmation_positions()
                    .map(|position| words[position as usize]),
            );
            let restored = restored_draft.confirm(restored_answers.as_slice()).unwrap();
            assert_eq!(
                created.account_export().unwrap(),
                restored.account_export().unwrap()
            );
        }
    }

    #[test]
    fn boxed_finish_clears_the_original_allocation_before_success_or_failure_returns() {
        for succeeds in [true, false] {
            let mut dice = Box::new(draft([9; 32]));
            append_ascii(
                &mut dice,
                "12345612345612345612345612345612345612345612345612",
            );
            let allocation = (&*dice) as *const DiceEntropyDraft;
            let mut observed = false;
            let result = dice.finish_boxed_with(
                |entropy, network| {
                    if succeeds {
                        VaultDraft::from_entropy_for_network(entropy, network)
                    } else {
                        Err(VaultError::EntropyUnavailable)
                    }
                },
                |cleared| {
                    assert_eq!(cleared as *const DiceEntropyDraft, allocation);
                    assert_eq!(*cleared.base, [0; 32]);
                    assert_eq!(*cleared.rolls, [0; MAX_DICE_ROLLS]);
                    assert_eq!(cleared.roll_count, 0);
                    assert_eq!(*cleared.face_counts, [0; 6]);
                    observed = true;
                },
            );
            assert!(observed);
            if succeeds {
                assert!(result.is_ok());
            } else {
                assert_eq!(result.err(), Some(VaultError::EntropyUnavailable));
            }
        }
    }
}
