use orchard::keys::{SpendAuthorizingKey, SpendingKey};
use pczt::{
    Pczt,
    roles::{signer::Signer, spend_finalizer::SpendFinalizer, tx_extractor::TransactionExtractor},
};
use vizor_vault_test_host::fixture::{SYNTHETIC_SENDER_SEED, effect_hash};
use zcash_protocol::consensus::{NetworkConstants, Parameters, TEST_NETWORK};

const FROZEN_PROVEN: &[u8] = include_bytes!("../../../fixtures/pczt-validation/proven.pczt");

fn sign_and_extract(bytes: &[u8]) -> Result<[u8; 32], String> {
    let pczt = Pczt::parse(bytes).map_err(|e| format!("parse: {e:?}"))?;
    let sk = SpendingKey::from_zip32_seed(
        &SYNTHETIC_SENDER_SEED,
        TEST_NETWORK.network_type().coin_type(),
        zip32::AccountId::ZERO,
    )
    .map_err(|e| format!("key derivation: {e:?}"))?;
    let ask = SpendAuthorizingKey::from(&sk);
    let real_spend = pczt
        .ironwood()
        .actions()
        .iter()
        .position(|action| action.spend().spend_auth_sig().is_none())
        .ok_or("missing unsigned real spend")?;
    let mut signer = Signer::new(pczt).map_err(|e| format!("signer: {e:?}"))?;
    signer
        .sign_ironwood(real_spend, &ask)
        .map_err(|e| format!("sign: {e:?}"))?;
    let finalized = SpendFinalizer::new(signer.finish())
        .finalize_spends()
        .map_err(|e| format!("spend finalizer: {e:?}"))?;
    let transaction = TransactionExtractor::new(finalized)
        .extract()
        .map_err(|e| format!("transaction extractor: {e:?}"))?;
    Ok(*transaction.txid().as_ref())
}

#[test]
fn frozen_real_proof_verifies_through_transaction_extraction() {
    let expected = effect_hash(FROZEN_PROVEN).unwrap();
    assert_eq!(sign_and_extract(FROZEN_PROVEN).unwrap(), expected);
}

#[test]
fn corrupted_frozen_proof_is_rejected_by_transaction_extraction() {
    let pczt = Pczt::parse(FROZEN_PROVEN).unwrap();
    let proof = pczt.ironwood().zkproof().as_ref().unwrap();
    let matches = FROZEN_PROVEN
        .windows(proof.len())
        .enumerate()
        .filter_map(|(index, window)| (window == proof.as_slice()).then_some(index))
        .collect::<Vec<_>>();
    assert_eq!(matches.len(), 1, "proof bytes must have one wire location");

    let mut corrupted = FROZEN_PROVEN.to_vec();
    corrupted[matches[0] + proof.len() / 2] ^= 1;
    let error = sign_and_extract(&corrupted).unwrap_err();
    assert!(
        error.contains("transaction extractor"),
        "unexpected rejection stage: {error}"
    );
}
