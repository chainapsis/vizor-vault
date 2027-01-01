//! Reconstruct the two ciphertexts committed by the v16 payment sighash.
//! The wallet supplies the note key and payload hash. The device cannot
//! establish that the recipient can recover this key from the payload.
#![forbid(unsafe_code)]

use orchard::{
    NoteVersion, bundle::commitments::OpaquePayloadHash, note_encryption::JoinSplitOutput,
};

pub(crate) fn rebuild(
    note: &orchard::Note,
    memo: &[u8; 512],
    ovk: &orchard::keys::OutgoingViewingKey,
    note_key: &[u8; 32],
    payload_hash: &OpaquePayloadHash,
) -> Option<JoinSplitOutput> {
    use chacha20poly1305::{ChaCha20Poly1305, KeyInit, aead::AeadInOut};
    use orchard::{note::ExtractedNoteCommitment, note_encryption::IronwoodDomain};
    use zcash_note_encryption::{Domain, OUT_CIPHERTEXT_SIZE};
    use zeroize::Zeroizing;

    const CONTEXT: &[u8] = b"ironwood-joinsplit-hybrid-mlkem1024-kemeleon-poc1";
    const NONCE: [u8; 12] = [0; 12];

    fn blake2b32(personal: &[u8; 16], parts: &[&[u8]]) -> [u8; 32] {
        let mut state = blake2b_simd::Params::new()
            .hash_length(32)
            .personal(personal)
            .to_state();
        for part in parts {
            state.update(part);
        }
        state.finalize().as_bytes().try_into().expect("32 bytes")
    }

    fn seal<const C: usize>(key: &[u8; 32], plaintext: &[u8]) -> [u8; C] {
        let mut ciphertext = [0u8; C];
        let (body, tag) = ciphertext.split_at_mut(plaintext.len());
        body.copy_from_slice(plaintext);
        let made = ChaCha20Poly1305::new(key.into())
            .encrypt_inout_detached((&NONCE).into(), &[], body.into())
            .expect("a note is short");
        tag.copy_from_slice(&made);
        ciphertext
    }

    if note.version() != NoteVersion::V3 {
        return None;
    }
    let esk = IronwoodDomain::derive_esk(note)?;
    let epk = IronwoodDomain::epk_bytes(&IronwoodDomain::ka_derive_public(note, &esk));
    let cmx: ExtractedNoteCommitment = note.commitment().into();
    let ctx_hash = blake2b32(b"ZcashIwDlvHybCtx", &[CONTEXT]);
    let ock = Zeroizing::new(blake2b32(
        b"Zcash_IrnJSplOck",
        &[
            ovk.as_ref(),
            &note.rho().to_bytes(),
            &cmx.to_bytes(),
            &epk.0,
        ],
    ));
    let outgoing_key = Zeroizing::new(blake2b32(
        b"ZcashIwDlvHybOck",
        &[&*ock, payload_hash.as_bytes(), &ctx_hash],
    ));
    let mut outgoing = Zeroizing::new([0u8; 64]);
    outgoing[..32].copy_from_slice(&note.recipient().to_raw_address_bytes()[11..]);
    outgoing[32..].copy_from_slice(note_key);
    let plaintext = Zeroizing::new(IronwoodDomain::note_plaintext_bytes(note, memo).0);
    let out_ciphertext: [u8; OUT_CIPHERTEXT_SIZE] = seal(&outgoing_key, &*outgoing);
    Some(JoinSplitOutput::from_parts(
        cmx,
        epk,
        seal(note_key, &*plaintext),
        out_ciphertext,
    ))
}
