//! Captured actual Vizor proposal/SDK outputs, never handcrafted PCZTs.

use std::{fs, path::PathBuf};

use seal_core::{
    spend_v2::SpendPolicyV2,
    transparent_operation::{TransparentOperationContext, validate_transparent_operation},
};
use seal_protocol::Message;
use seal_test_host::transparent_operation::verify_and_finalize_operation;

#[test]
fn actual_vizor_transparent_inputs_and_return_shielding_verify_on_both_networks() {
    let root =
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/transparent-operations");
    let mut count = 0;
    for entry in fs::read_dir(root).unwrap() {
        let path = entry.unwrap().path();
        if !path.is_dir() {
            continue;
        }
        let read = |name| fs::read(path.join(name)).unwrap();
        let Message::AccountPairingEnvelopeV1(paired) =
            Message::decode(&read("account.cbor")).unwrap()
        else {
            panic!("paired account kind")
        };
        let context = TransparentOperationContext::from_pairing(&paired).unwrap();
        let Message::TransparentOperationRequest(request) =
            Message::decode(&read("request.cbor")).unwrap()
        else {
            panic!("request kind")
        };
        let Message::TransparentOperationResponse(response) =
            Message::decode(&read("response.cbor")).unwrap()
        else {
            panic!("response kind")
        };
        let validated = validate_transparent_operation(
            SpendPolicyV2::provisional(request.network),
            &request,
            &context,
        )
        .unwrap();
        let reviewed: serde_json::Value = serde_json::from_slice(&read("review.json")).unwrap();
        assert_eq!(serde_json::to_value(validated.review()).unwrap(), reviewed);
        if path.file_name().unwrap() == "transparent-input-shielded-memo-testnet" {
            let recipient = validated.review().recipient.as_ref().unwrap();
            assert_eq!(recipient.memo_kind, "text");
            assert_eq!(
                &recipient.memo.as_ref().unwrap()[..29],
                b"Synthetic offline signer memo"
            );
        }
        if path
            .file_name()
            .unwrap()
            .to_str()
            .unwrap()
            .starts_with("shield-")
        {
            // One transparent input plus two Ironwood actions is three ZIP-317 actions.
            assert_eq!(validated.review().total_fee_zat, 15_000);
            assert_eq!(validated.review().total_debit_zat, 15_000);
            assert!(validated.review().recipient.is_none());
        }
        let linked = request.transactions.len() == 2;
        let originals = if linked {
            vec![read("parent.pczt"), read("child.pczt")]
        } else {
            vec![read("base.pczt")]
        };
        let proven = if linked {
            vec![read("parent-proven.pczt"), read("child-proven.pczt")]
        } else {
            vec![read("proven.pczt")]
        };
        let transactions =
            verify_and_finalize_operation(&context, &request, &response, &originals, &proven)
                .unwrap();
        // Binding authorizations may be randomized while the effects stay exact.
        let parse = |bytes: &[u8]| {
            zcash_primitives::transaction::Transaction::read(
                bytes,
                zcash_protocol::consensus::BranchId::Nu6_3,
            )
            .unwrap()
        };
        let expected = if linked {
            vec![read("parent-final.tx"), read("child-final.tx")]
        } else {
            vec![read("final.tx")]
        };
        assert_eq!(transactions.len(), expected.len());
        for (actual, expected) in transactions.iter().zip(&expected) {
            assert_eq!(parse(actual).txid(), parse(expected).txid());
        }
        count += 1;
    }
    assert_eq!(count, 12);
}
