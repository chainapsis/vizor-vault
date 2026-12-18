//! Exercise the native scan owner before a review can reach a platform adapter.
//! The public review has no PQ input count. Use actual NU8 requests here.

#[path = "../../../../test-support/pq_pczt.rs"]
mod pq_pczt;

use super::*;
use vault_protocol::{pq_transparent::MAX_PQ_INPUTS, signing_limits::MAX_PQ_OUTPUTS};
use vault_test_host::pq_wallet::EXPIRY_HEIGHT;

const NETWORKS: [NetworkId; 2] = [NetworkId::Mainnet, NetworkId::Testnet];

fn refused(request: &PqTransparentRequest, expected: VaultNativeStatus) {
    let before = signing_activity();
    assert_eq!(review(request).err(), Some(expected));
    assert_eq!(signing_activity(), before);
    assert_retired();
}

fn reviewed(request: &PqTransparentRequest) -> Value {
    let candidate = review(request).unwrap();
    let (shown, _) = candidate.shown().unwrap();
    assert_eq!(
        crate::vault_round_terminal_cancel(candidate.terminal_cancel),
        VaultNativeStatus::Ok
    );
    assert_retired();
    shown
}

#[test]
fn seventeen_pq_inputs_are_refused_before_review_and_sixteen_can_follow() {
    assert_eq!(MAX_PQ_INPUTS, 16);
    for network in NETWORKS {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_on(network);
        let wallet = PqWallet::public_on(network, "").unwrap();
        let account = account_for(network, None);
        let mut payment = wallet.payment().unwrap();
        payment.inputs = vec![wallet.input(0).unwrap(); MAX_PQ_INPUTS + 1];
        let over = wallet.build(&payment).unwrap();
        // One parent isolates input admission from the funding transaction cap.
        assert_eq!(over.funding.len(), 1);
        refused(
            &request_for(1, network, account, &over),
            VaultNativeStatus::UnsupportedRequest,
        );

        payment.inputs.pop();
        let at = wallet.build(&payment).unwrap();
        let shown = reviewed(&request_for(2, network, account, &at));
        assert_eq!(
            shown["content"]["input_zat"],
            COIN_VALUE * MAX_PQ_INPUTS as u64
        );
        assert_eq!(
            shown["projected_response_geometry"]["canonical_bytes"],
            125_145
        );
    }
}

#[test]
fn seventeen_outputs_exceed_the_shared_budget_even_across_output_kinds() {
    assert_eq!(MAX_PQ_OUTPUTS, 16);
    for network in NETWORKS {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_on(network);
        let wallet = PqWallet::public_on(network, "").unwrap();
        let account = account_for(network, None);
        // One recipient; the others pay this account's own key.
        let own = Output {
            to: Receiver::PqTransparent(wallet.commitment(0).unwrap()),
            value: Some(1_234),
            origin: Some(wallet.origin(0).unwrap()),
        };
        for receiver in [Receiver::PqTransparent([7; 32]), Receiver::P2pkh] {
            let mut payment = wallet.payment().unwrap();
            let change = payment.outputs.pop().unwrap();
            payment.outputs = vec![Output {
                to: receiver,
                value: Some(1_234),
                origin: None,
            }];
            payment
                .outputs
                .extend(vec![own.clone(); MAX_PQ_OUTPUTS - 1]);
            payment.outputs.push(change);
            let over = wallet.build(&payment).unwrap();
            refused(
                &request_for(3, network, account, &over),
                VaultNativeStatus::ResourceLimit,
            );

            payment.outputs.remove(1);
            let at = wallet.build(&payment).unwrap();
            let shown = reviewed(&request_for(4, network, account, &at));
            assert_eq!(
                shown["content"]["outputs"].as_array().unwrap().len(),
                MAX_PQ_OUTPUTS
            );
        }
    }
}

#[test]
fn pq_expiry_must_reach_the_selected_networks_nu8_activation() {
    for network in NETWORKS {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_on(network);
        let wallet = PqWallet::public_on(network, "").unwrap();
        let account = account_for(network, None);
        let floor = vault_test_host::fixture::standard_nu8_activation_height(network).unwrap();
        // The synthetic builder activates NU8 later than either standard
        // network. Change only the unique expiry in its unsigned PCZT.
        let mut unsigned = wallet.build(&wallet.payment().unwrap()).unwrap();
        let original = unsigned.pczt.clone();
        let mut expiring = |height: u32, id| {
            unsigned.pczt = pq_pczt::replace_once(
                &original,
                &pq_pczt::varint(EXPIRY_HEIGHT),
                &pq_pczt::varint(height),
            );
            request_for(id, network, account, &unsigned)
        };
        refused(
            &expiring(floor - 1, 5),
            VaultNativeStatus::ConsensusBranchExpiry,
        );
        let shown = reviewed(&expiring(floor, 6));
        assert_eq!(shown["content"]["expiry_height"], floor);
    }
}
