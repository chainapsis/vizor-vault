use super::*;
use std::cell::Cell;

fn hidden_outcome(outcome: u32, terminal: [u8; 32]) -> VaultRoundHiddenAcknowledgeResult {
    VaultRoundHiddenAcknowledgeResult {
        status: VaultNativeStatus::Ok,
        outcome,
        review: VaultNativeToken { bytes: [1; 32] },
        request_retire: VaultNativeToken { bytes: [2; 32] },
        terminal_cancel: VaultNativeToken { bytes: terminal },
        response: VaultRoundResponseHandle {
            display: VaultNativeToken { bytes: [0; 32] },
            acknowledgement: VaultNativeToken { bytes: [0; 32] },
        },
    }
}

#[test]
fn failed_hidden_replacement_delivery_cancels_the_exact_terminal_owner() {
    let cancelled = Cell::new(None);
    let terminal = [0x3d; 32];
    let packet = round_hidden_outcome_packet_with(
        hidden_outcome(3, terminal),
        |_, _| Err(VaultNativeStatus::Internal),
        |token| {
            cancelled.set(Some(token.bytes));
            VaultNativeStatus::Ok
        },
    );
    assert!(packet.is_null());
    assert_eq!(cancelled.get(), Some(terminal));
}

#[test]
fn failed_hidden_replay_delivery_does_not_cancel_the_retained_owner() {
    let cancelled = Cell::new(false);
    let packet = round_hidden_outcome_packet_with(
        hidden_outcome(2, [0; 32]),
        |_, _| Err(VaultNativeStatus::Internal),
        |_| {
            cancelled.set(true);
            VaultNativeStatus::Ok
        },
    );
    assert!(packet.is_null());
    assert!(!cancelled.get());
}
