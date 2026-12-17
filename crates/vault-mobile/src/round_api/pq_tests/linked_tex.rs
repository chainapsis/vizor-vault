use super::*;
use serde_json::json;

#[test]
fn linked_tex_adapter_contract_matches_fresh_approvals_and_retry() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    let wallet = wallet();
    let pair = wallet.linked_tex(false).unwrap();
    let network = NetworkId::Testnet;
    let account = testnet_account(None);
    let linked =
        |child: &[u8], proof: Option<&[u8; 64]>| pair.request(network, account, child, proof);
    let mut cases = Vec::new();
    let standalone = request(0x83, &pair.parent);
    let prior = review(&standalone).unwrap();
    cases.push(json!({"id":"standalone","review":prior.shown().unwrap().0}));
    assert_eq!(
        crate::vault_round_terminal_cancel(prior.terminal_cancel),
        VaultNativeStatus::Ok
    );
    let mut approval = None;
    for step in ["tex_funding", "tex_payment", "retry"] {
        let request = linked(&pair.child.pczt, approval.as_ref());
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
        let first = approval.is_none();
        assert_eq!(
            content["action"],
            if first { "tex_funding" } else { "tex_payment" }
        );
        assert_eq!(content["outputs"][0]["role"], "intermediate");
        assert_eq!(content["outputs"][1]["headline"], true);
        assert_eq!(
            content["headline_zat"],
            COIN_VALUE - pair.parent.fee - pair.child.fee
        );
        assert_eq!(content["fee_zat"], pair.parent.fee + pair.child.fee);
        let handle = finish_with(scanned.approve().unwrap(), &selection).unwrap();
        let cycles: &[(usize, usize)] = if first {
            &[(600, 14), (200, 40), (100, 80)]
        } else {
            &[(600, 1), (100, 2)]
        };
        let (metadata, response) = displayed_in(handle, cycles);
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
        if first {
            completes(&pair.parent, &response, &wallet);
            approval = Some(*response.tex_approval().unwrap());
            let changed = wallet
                .tex_child(&pair.payment, pair.recipient, pair.child.fee + 1)
                .unwrap();
            assert_eq!(
                review(&linked(&changed.pczt, approval.as_ref())).err(),
                Some(VaultNativeStatus::BindingMismatch)
            );
        } else {
            pair.child
                .complete_coins(&[response.transparent_signatures()[0].signature])
                .unwrap();
        }
        if step != "retry" {
            cases.push(json!({"id":step,"review":shown}));
            let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("../../fixtures/hash-domains-v1/adapter-contracts/pq-inputs");
            crate::adapter_contracts::check_file(
                &root.join(format!("{step}.request.cbor")),
                &request.encode().unwrap(),
            );
        }
    }
    crate::adapter_contracts::check(
        "bonsai-tex.json",
        json!({"public_fixture":true,"normalized_fields":[],"cases":cases}),
    );
}
