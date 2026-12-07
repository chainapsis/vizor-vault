//! Bounded local activity metadata sealed without reopening custody or exporting a key.
use super::*;
use sha2_secret::{Digest, Sha256};

const DOMAIN: &[u8] = b"vizor-vault-activity-v1";
const PLAINTEXT_BYTES: usize = 182;
pub const SEALED_BYTES: usize = 1 + 12 + PLAINTEXT_BYTES + 16;

pub(super) fn root_context(
    root: &RootRecord,
) -> Result<Box<Zeroizing<[u8; 32]>>, MultiWalletError> {
    let mut hash = Sha256::new();
    hash.update(b"vizor-vault-activity-root-v1");
    hash.update(root.key()?);
    hash.update(root.store);
    let mut context = zero_box();
    hash.finalize_into((&mut **context).into());
    Ok(context)
}

pub(super) fn derive_key(
    plain: &WalletPlaintext,
    selection: WalletSelection,
    context: &[u8; 32],
) -> Box<Zeroizing<[u8; 32]>> {
    // Both factors are already open during the ordinary authenticated slot read.
    // Separate fixed-length domains retain a metadata-only key, not entropy or
    // a root capability. Neither a copied phrase nor the OS root alone opens it.
    let mut hash = Sha256::new();
    hash.update(b"vizor-vault-activity-key-v1");
    hash.update(context);
    hash.update(&plain.0[..32]);
    hash.update(selection.store);
    hash.update(selection.wallet);
    let mut key = zero_box();
    hash.finalize_into((&mut **key).into());
    key
}

fn aad(selection: WalletSelection) -> Vec<u8> {
    [
        DOMAIN,
        selection.store.as_slice(),
        selection.wallet.as_slice(),
    ]
    .concat()
}
fn plain_length(bytes: &[u8]) -> Result<usize, MultiWalletError> {
    if bytes.len() < 2 || bytes[0] != 1 || bytes[1] > 20 {
        return Err(MultiWalletError::InvalidInput);
    }
    let length = 2 + usize::from(bytes[1]) * 9;
    if bytes.len() < length {
        return Err(MultiWalletError::InvalidInput);
    }
    for event in bytes[2..length].chunks_exact(9) {
        let time = u64::from_be_bytes(event[1..].try_into().expect("fixed event timestamp"));
        if !(1..=10).contains(&event[0]) || time > 8_640_000_000_000_000 {
            return Err(MultiWalletError::InvalidInput);
        }
    }
    Ok(length)
}
impl SelectedWallet {
    /// Fixed-size ciphertext hides event count as well as kinds and timestamps.
    pub fn seal_activity(&self, bytes: &[u8]) -> Result<Zeroizing<Vec<u8>>, MultiWalletError> {
        if plain_length(bytes)? != bytes.len() {
            return Err(MultiWalletError::InvalidInput);
        }
        let mut padded = Zeroizing::new([0; PLAINTEXT_BYTES]);
        padded[..bytes.len()].copy_from_slice(bytes);
        let nonce = random()?;
        let encrypted = crypt(
            &self.activity_key,
            &nonce,
            &aad(self.selection),
            padded.as_slice(),
            true,
        )?;
        let mut output = Zeroizing::new(Vec::with_capacity(SEALED_BYTES));
        output.push(1);
        output.extend_from_slice(&nonce);
        output.extend_from_slice(&encrypted);
        Ok(output)
    }
    pub fn open_activity(&self, bytes: &[u8]) -> Result<Zeroizing<Vec<u8>>, MultiWalletError> {
        if bytes.len() != SEALED_BYTES || bytes[0] != 1 {
            return Err(MultiWalletError::InvalidInput);
        }
        let mut plain = crypt(
            &self.activity_key,
            bytes[1..13].try_into().expect("fixed activity nonce"),
            &aad(self.selection),
            &bytes[13..],
            false,
        )?;
        let length = plain_length(&plain)?;
        if plain[length..].iter().any(|b| *b != 0) {
            return Err(MultiWalletError::InvalidInput);
        }
        plain.truncate(length);
        Ok(plain)
    }
}
