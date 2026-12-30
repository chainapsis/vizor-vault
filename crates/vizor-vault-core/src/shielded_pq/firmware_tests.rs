//! Fixed wire and SigHash pairs from wallet-libraries 6dcfc04a,
//! pq_shielded/keystone.rs::requests_match_the_firmware. These Mainnet
//! samples exercise encoding and hashing only, never review or authorization.
use super::{
    facts::Group,
    rebuild::Transaction,
    sighash, signer,
    test_host::{notes, output, request},
};
use orchard::{
    Address, NoteVersion,
    bundle::{
        commitments::hash_ironwood_opaque_payload,
        opaque_payloads::{OPAQUE_PAYLOAD_LEN, OpaquePayload},
    },
    hardware_wallet::{
        DeviceSecrets, JoinSplitNotes, KeyCommitment, KeyCommitmentExtra, OrchardRecoveryNotes,
        TrapdoorSecret, bonsai_viewing_key,
    },
    keys::{FullViewingKey, SpendingKey},
    note_encryption::JoinSplitOutput,
    value::NoteValue,
};
use transparent::address::TransparentAddress;
use zcash_keys::address::UnifiedAddress;
use zcash_primitives::transaction::v7::{Header, ironwood_joinsplit::JoinSplit};
use zcash_protocol::{
    consensus::{BranchId, NetworkConstants, NetworkType},
    memo::MemoBytes,
    value::ZatBalance,
};
use zip32::Scope;

fn sample<const N: usize, const M: usize>(
    old: &FullViewingKey,
    new: &FullViewingKey,
    secret: &TrapdoorSecret,
    outputs: [(Address, Option<String>, u64, &[u8]); M],
    orchard: bool,
) -> [String; 2] {
    let header = Header {
        consensus_branch_id: BranchId::Nu9.into(),
        expiry_height: 1000,
    };
    let mut body = vec![1, N as u8, M as u8];
    let payment = N == 5;
    let key = if payment { new } else { old };
    let mut amounts = [0; N];
    amounts[..2].copy_from_slice(&[70_000, 40_000]);
    let inputs = notes(&mut body, key, NoteVersion::V3, 1, amounts);
    let made = std::array::from_fn::<_, M, _>(|i| {
        (
            outputs[i].0,
            NoteValue::from_raw(outputs[i].2),
            [3 + i as u8; 32],
        )
    });
    let js = JoinSplitNotes::new(key, inputs, made).unwrap();
    let mut tx = Transaction::default();
    let mut sealed = vec![];
    for (i, (note, (_, text, amount, memo))) in js.outputs().iter().zip(outputs).enumerate() {
        let payload = OpaquePayload::from_bytes(vec![11 + i as u8; OPAQUE_PAYLOAD_LEN]).unwrap();
        let hash = hash_ironwood_opaque_payload(&payload);
        let memo = MemoBytes::from_bytes(memo).unwrap();
        output(
            &mut body,
            note,
            *hash.as_bytes(),
            &memo,
            text.as_deref(),
            amount == 0,
        );
        let scope = if text.is_none() && amount != 0 {
            Scope::Internal
        } else {
            Scope::External
        };
        sealed.push(JoinSplitOutput::rebuild(&new.to_ovk(scope), *note, *memo.as_array()).unwrap());
        tx.hashes.push(hash);
    }
    tx.splits.push(JoinSplit {
        nullifiers: js.nullifiers().to_vec(),
        value_balance: ZatBalance::from_i64(js.value_balance()).unwrap(),
        outputs: sealed,
    });
    let mut spends = vec![];
    let commitment = (!payment).then(|| {
        body.push(orchard.into());
        if orchard {
            let inputs = notes(
                &mut body,
                old,
                NoteVersion::V2,
                21,
                [60_000, 30_000, 0, 0, 0, 0, 0, 0, 0, 0],
            );
            let spent = OrchardRecoveryNotes::new(old, inputs).unwrap();
            spends.push(Group {
                inputs: inputs.map(|n| n.value().inner()),
                nullifiers: spent.nullifiers().map(|nf| nf.to_bytes()),
                balance: spent.value_balance(),
            });
        }
        let extra = KeyCommitmentExtra::for_key_switch(&js.nullifiers()[0]);
        KeyCommitment::derive(old, &extra, &secret.trapdoor(&extra)).to_bytes()
    });
    let digest = sighash::digest(header, 10_000, &tx, commitment.as_ref(), &spends).unwrap();
    let bytes = request(
        if payment { 3 } else { 1 },
        header,
        10_000,
        payment.then_some(digest),
        &body,
    );
    let hash = blake2b_simd::Params::new().hash_length(32).hash(&bytes);
    [
        hash.to_hex().to_string(),
        digest.iter().map(|b| format!("{b:02x}")).collect(),
    ]
}

#[test]
fn requests_match_the_firmware() {
    assert_eq!(OPAQUE_PAYLOAD_LEN, 1690);
    let sk = |seed| {
        SpendingKey::from_zip32_seed(
            &[seed; 32],
            NetworkType::Main.coin_type(),
            zip32::AccountId::ZERO,
        )
        .unwrap()
    };
    let ours = sk(7);
    let old = FullViewingKey::from(&ours);
    let secret = TrapdoorSecret::from_spending_key(&ours);
    let new = bonsai_viewing_key(
        &old,
        &signer(&mut DeviceSecrets::derive(&ours)).public_key(),
    )
    .unwrap();
    let theirs = FullViewingKey::from(&sk(9)).address_at(0u32, Scope::External);
    let mine = new.address_at(0u32, Scope::External);
    let change = new.address_at(0u32, Scope::Internal);
    let address = |to, transparent| {
        Some(
            UnifiedAddress::from_receivers(Some(to), None, transparent, None, None)
                .unwrap()
                .to_zcash_address(NetworkType::Main)
                .encode(),
        )
    };
    let entered = || address(theirs, Some(TransparentAddress::PublicKeyHash([5; 20])));
    let empty = &[0xf6][..];
    assert_eq!(
        sample::<5, 5>(
            &old,
            &new,
            &secret,
            [
                (theirs, entered(), 50_000, b"Invoice 42\nThanks, Bob!"),
                (theirs, address(theirs, None), 10_000, empty),
                (mine, address(mine, None), 20_000, &[b'~'; 512]),
                (change, None, 20_000, empty),
                (theirs, None, 0, empty),
            ],
            false
        ),
        [
            "b38f6a827f50fe9de3a15e15f061a877a16e8cda2f1895ef478e22bbe85c09ce",
            "42a63d1971cc599169b5964a2913e282d80f0b9a5738d389645be540a3b86cbe",
        ]
    );
    assert_eq!(
        sample::<10, 2>(
            &old,
            &new,
            &secret,
            [
                (theirs, entered(), 60_000, b"Lunch"),
                (change, None, 40_000, empty),
            ],
            false
        ),
        [
            "4550389a78ab111c04d5aee7998df1b8b25520be7b67a88364b7dd91642cb90e",
            "df1324f02c5c2e16aa7a3ccfdd9a218afdb32d0a355b3d02fdbcd1f8a52dfb9c",
        ]
    );
    assert_eq!(
        sample::<10, 2>(
            &old,
            &new,
            &secret,
            [(change, None, 190_000, empty), (theirs, None, 0, empty),],
            true
        ),
        [
            "8482ccc99cab080add40e080c90a80af5b461aa5f04a9ebb9dc179c6f69c862c",
            "1fb2f55bb2fe118ea3d990cd5f2f78f1d117786236db214f52469a9dfc6e3361",
        ]
    );
}
