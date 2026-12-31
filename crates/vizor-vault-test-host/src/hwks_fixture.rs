//! Synthetic wallet outputs and deterministic randomness for HWKS fixtures.
use chacha20poly1305::{ChaCha20Poly1305, KeyInit, aead::AeadInOut};
use libcrux_ml_kem::{ENCAPS_SEED_SIZE, KEY_GENERATION_SEED_SIZE, mlkem1024};
use orchard::{
    Note,
    bundle::opaque_payloads::{OPAQUE_PAYLOAD_LEN, OpaquePayload},
    keys::OutgoingViewingKey,
    note_encryption::{IronwoodDomain as DomainV3, JoinSplitOutput},
};
use zcash_note_encryption::Domain;

fn seal<const N: usize>(key: &[u8; 32], plaintext: &[u8]) -> [u8; N] {
    let mut result = [0; N];
    let (body, tag) = result.split_at_mut(plaintext.len());
    body.copy_from_slice(plaintext);
    let cipher = ChaCha20Poly1305::new_from_slice(key).unwrap();
    tag.copy_from_slice(
        &cipher
            .encrypt_inout_detached((&[0; 12]).into(), &[], body.into())
            .unwrap(),
    );
    result
}

fn digest(personal: &[u8; 16], parts: &[&[u8]]) -> [u8; 32] {
    let mut hash = blake2b_simd::Params::new()
        .hash_length(32)
        .personal(personal)
        .to_state();
    for part in parts {
        hash.update(part);
    }
    hash.finalize().as_bytes().try_into().unwrap()
}

/// Negative fixture following Common's a_later_hybrid_output_fits_the_same_fields.
/// This raw ML-KEM construction is never a delivery option.
pub fn hybrid_output(
    note: Note,
    memo: [u8; 512],
    ovk: &OutgoingViewingKey,
) -> (JoinSplitOutput, OpaquePayload) {
    let pair = mlkem1024::generate_key_pair([5; KEY_GENERATION_SEED_SIZE]);
    let (ciphertext, kem) = mlkem1024::encapsulate(pair.public_key(), [6; ENCAPS_SEED_SIZE]);
    let mut data = ciphertext.as_slice().to_vec();
    data.resize(OPAQUE_PAYLOAD_LEN, 9);
    let payload = OpaquePayload::from_bytes(data).unwrap();
    let hash = transaction_wire::ironwood_opaque_payload_hash(payload.as_bytes());
    let ctx = digest(b"ZcashIwDlvHybCtx", &[b"ironwood-hybrid-mlkem1024-v1"]);
    let esk = DomainV3::derive_esk(&note).unwrap();
    let epk = DomainV3::epk_bytes(&DomainV3::ka_derive_public(&note, &esk));
    let cmx = DomainV3::cmstar(&note);
    let agreed = DomainV3::ka_agree_enc(&esk, &DomainV3::get_pk_d(&note));
    let ecdh = DomainV3::kdf(agreed, &epk);
    let key = digest(
        b"ZcashIwDlvHybKDF",
        &[ecdh.as_bytes(), &epk.0, &kem, &cmx.to_bytes(), &hash, &ctx],
    );
    let ock = digest(
        b"Zcash_IrnJSplOck",
        &[
            ovk.as_ref(),
            &note.rho().to_bytes(),
            &cmx.to_bytes(),
            &epk.0,
        ],
    );
    let out_key = digest(b"ZcashIwDlvHybOck", &[&ock, &hash, &ctx]);
    let outgoing = [&note.recipient().to_raw_address_bytes()[11..], &key].concat();
    let sealed = JoinSplitOutput::from_parts(
        cmx,
        epk,
        seal(&key, &DomainV3::note_plaintext_bytes(&note, &memo).0),
        seal(&out_key, &outgoing),
    );
    (sealed, payload)
}

pub use transaction_wire::ironwood_opaque_payload_hash;

pub fn random_output(
    note: Note,
    memo: [u8; 512],
    ovk: &OutgoingViewingKey,
) -> (JoinSplitOutput, OpaquePayload) {
    // Reproducible filler for the public synthetic HWKS vectors.
    use rand::{SeedableRng, rngs::StdRng};
    let mut rng = StdRng::from_seed(*note.rseed().as_bytes());
    JoinSplitOutput::encrypt(Some(ovk), note, memo, &mut rng).unwrap()
}

/// Reproduce wallet-libraries' hybrid_addresses_match_the_firmware RNG stream.
pub fn hybrid_rng() -> impl rand::CryptoRng {
    use rand::{SeedableRng, rngs::StdRng};
    StdRng::from_seed([7; 32])
}
