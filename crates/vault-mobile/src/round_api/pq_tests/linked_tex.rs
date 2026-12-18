use super::*;
use serde_json::json;

#[test]
fn linked_tex_adapter_contract_signs_both_transactions_in_one_approval() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    let wallet = wallet();
    let pair = wallet.linked_tex(false).unwrap();
    let network = NetworkId::Testnet;
    let account = testnet_account(None);
    let mut cases = Vec::new();
    let standalone = request(0x83, &pair.parent);
    let prior = review(&standalone).unwrap();
    cases.push(json!({"id":"standalone","review":prior.shown().unwrap().0}));
    assert_eq!(
        crate::vault_round_terminal_cancel(prior.terminal_cancel),
        VaultNativeStatus::Ok
    );
    let request = pair.request(network, account, &pair.child.pczt);
    let mut first = None;
    // A retry is the same request, scanned, reviewed and approved afresh.
    for attempt in 0..2 {
        let scanned = review(&request).unwrap();
        let snapshot =
            crate::round_api::review(&RoundReviewHandle::from_token(scanned.review.clone()))
                .unwrap();
        let [edge] = snapshot.verified_intermediates() else {
            panic!("missing verified edge")
        };
        assert_eq!(edge.action_index(), 0);
        assert_eq!(edge.value_zat(), pair.payment.coins[0].value);
        drop(snapshot);
        let (shown, _) = scanned.shown().unwrap();
        let content = &shown["content"];
        assert_eq!(content["action"], "tex_payment");
        assert_eq!(content["input_kind"], "pq_transparent");
        assert_eq!(content["outputs"][0]["role"], "intermediate");
        assert_eq!(content["outputs"][1]["headline"], true);
        assert_eq!(
            content["headline_zat"],
            COIN_VALUE - pair.parent.fee - pair.child.fee
        );
        assert_eq!(content["fee_zat"], pair.parent.fee + pair.child.fee);
        let handle = finish_with(scanned.approve().unwrap(), &selection).unwrap();
        let (metadata, response) = displayed_in(handle, &[(600, 14), (200, 40), (100, 80)]);
        response.verify_binding(&request).unwrap();
        assert_eq!(
            metadata["canonicalBytes"],
            shown["projected_response_geometry"]["canonical_bytes"]
        );
        assert_eq!(
            crate::vault_round_terminal_cancel(scanned.terminal_cancel),
            VaultNativeStatus::Ok
        );
        assert_retired();
        // One response completes both transactions exactly as their own signer would.
        completes(&pair.parent, &response, &wallet);
        let [child] = response.transparent_signatures() else {
            panic!("one signature for B")
        };
        assert_eq!(
            pair.child
                .complete_coins(&[child.compact().unwrap()])
                .unwrap(),
            wallet.sign_coins_itself(&pair.child).unwrap().1
        );
        if attempt == 0 {
            cases.push(json!({"id":"tex_payment","review":shown}));
            let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("../../fixtures/hash-domains-v1/adapter-contracts/pq-inputs");
            crate::adapter_contracts::check_file(
                &root.join("tex_payment.request.cbor"),
                &request.encode().unwrap(),
            );
            first = Some(response);
        } else {
            assert_eq!(Some(response), first);
        }
    }
    crate::adapter_contracts::check(
        "bonsai-tex.json",
        json!({"public_fixture":true,"normalized_fields":[],"cases":cases}),
    );
}
