use super::*;
use sha2::{Digest as _, Sha256};

pub(super) fn derive_quiz_payload(
    draft: VaultDraft,
) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    let material = draft
        .complete_backup_quiz()
        .map_err(|_| VaultNativeStatus::InvalidInput)?;
    let payload = material
        .protected_payload()
        .map_err(|_| VaultNativeStatus::Internal)?;
    Ok(Zeroizing::new(payload.to_vec()))
}

pub(super) fn finish_quiz(owner: &mut DraftOwner, token: VaultNativeToken, now: Instant) {
    let words = packet_words(&owner.words(&token, now).unwrap());
    let mut state = owner
        .quiz_payload(&token, now, VaultDraft::begin_backup_quiz)
        .unwrap();
    for word in words {
        let generation = u64::from_be_bytes(state[4..12].try_into().unwrap());
        let position = state[12..]
            .chunks_exact(2)
            .position(|v| u16::from_be_bytes(v.try_into().unwrap()) == word)
            .unwrap() as u8;
        state = owner
            .quiz_payload(&token, now, |draft| {
                draft.choose_backup_word(generation, position)
            })
            .unwrap();
    }
    assert_eq!(
        state[1],
        vizor_vault_store::native_vault::BackupQuizOutcome::Complete as u8
    );
}

pub(super) fn complete_creation(
    owner: &mut DraftOwner,
    token: VaultNativeToken,
    now: Instant,
) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    let draft = owner.take_quiz_completion(&token, now)?;
    owner.commit_confirmation(&token, derive_quiz_payload(draft), now)
}

pub(super) fn complete_restore(
    owner: &mut DraftOwner,
    token: VaultNativeToken,
    now: Instant,
) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    let draft = owner.take_restore_completion(&token, now)?;
    let payload = derive_restored_payload(draft);
    owner.commit_confirmation(&token, payload, now)
}

pub(super) fn words() -> Zeroizing<Vec<u16>> {
    let mut words = Zeroizing::new(vec![0; WORD_COUNT]);
    words[23] = 102;
    words
}

pub(super) fn packet_words(bytes: &[u8]) -> [u16; WORD_COUNT] {
    assert_eq!(bytes.len(), WORD_COUNT * 2);
    let mut words = [0; WORD_COUNT];
    for (target, pair) in words.iter_mut().zip(bytes.chunks_exact(2)) {
        *target = u16::from_be_bytes([pair[0], pair[1]]);
    }
    words
}

pub(super) fn entropy_from_words(words: &[u16; WORD_COUNT]) -> [u8; 32] {
    let mut entropy = [0; 32];
    for (index, word) in words.iter().enumerate() {
        for bit in 0..11 {
            let offset = index * 11 + bit;
            if offset < 256 {
                entropy[offset / 8] |= (((word >> (10 - bit)) & 1) as u8) << (7 - offset % 8);
            }
        }
    }
    let checksum = <[u8; 32]>::from(Sha256::digest(entropy));
    assert_eq!((words[23] & 0xff) as u8, checksum[0]);
    entropy
}

pub(super) fn words_from_entropy(entropy: [u8; 32]) -> [u16; WORD_COUNT] {
    let checksum = <[u8; 32]>::from(Sha256::digest(entropy));
    let mut bits = [0; 33];
    bits[..32].copy_from_slice(&entropy);
    bits[32] = checksum[0];
    let mut words = [0; WORD_COUNT];
    for (index, target) in words.iter_mut().enumerate() {
        let mut word = 0u16;
        for bit in 0..11 {
            let offset = index * 11 + bit;
            word |= u16::from((bits[offset / 8] >> (7 - offset % 8)) & 1) << (10 - bit);
        }
        *target = word;
    }
    words
}
