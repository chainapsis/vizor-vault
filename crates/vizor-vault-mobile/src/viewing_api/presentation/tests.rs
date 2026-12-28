use super::*;
use serde_json::json;
use vizor_vault_store::native_vault::{VaultDraft, WORD_COUNT};

fn payload() -> Zeroizing<Vec<u8>> {
    let mut words = Zeroizing::new([0_u16; WORD_COUNT]);
    words[23] = 102;
    Zeroizing::new(
        VaultDraft::restore_for_network(words.as_slice(), NetworkId::Mainnet)
            .unwrap()
            .complete_restore()
            .unwrap()
            .protected_payload()
            .unwrap()
            .to_vec(),
    )
}

fn open_hidden(payload: &[u8]) {
    let begin = vault_passphrase_context_begin();
    let phrase = b"public snapshot fixture";
    assert_eq!(begin.status, VaultNativeStatus::Ok);
    // SAFETY: Public fixture slices remain live and immutable through both calls.
    unsafe {
        assert_eq!(
            vault_passphrase_context_submit(
                begin.context.clone(),
                phrase.as_ptr(),
                phrase.len(),
                phrase.as_ptr(),
                phrase.len()
            ),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            vault_custody_passphrase_context_prepare(
                begin.context.clone(),
                payload.as_ptr(),
                payload.len()
            ),
            VaultNativeStatus::Ok
        );
    }
    assert_eq!(
        vault_passphrase_context_commit(begin.context),
        VaultNativeStatus::Ok
    );
}

fn metadata(method: &str, snapshot: &VaultSessionSnapshotResult, id: u8) -> serde_json::Value {
    json!({"method":method, "contextKind":if snapshot.kind == 2 {"passphrase"} else {"base"},
        "contextGeneration":snapshot.generation.to_string(), "id":hex::encode([id; 32])})
}

fn call(stage: u32, input: &serde_json::Value) -> VaultWalletContextCheckResult {
    let bytes = serde_json::to_vec(input).unwrap();
    // SAFETY: The bounded owned metadata remains live for this synchronous call.
    unsafe { vault_wallet_context_check(stage, bytes.as_ptr(), bytes.len()) }
}

#[test]
fn handle_must_be_exact_lowercase_hex() {
    assert!(id(Some(&"0a".repeat(32))).is_ok());
    assert_eq!(
        id(Some(&"0A".repeat(32))),
        Err(VaultNativeStatus::InvalidInput)
    );
    assert_eq!(
        id(Some(&"0a".repeat(31))),
        Err(VaultNativeStatus::InvalidInput)
    );
    assert_eq!(
        id(Some(&"z".repeat(64))),
        Err(VaultNativeStatus::InvalidInput)
    );
}

#[test]
fn actual_context_projection_is_monotone_through_hidden_close_and_lock() {
    let _serial = crate::global_c_abi_test_guard();
    let initial = vault_session_snapshot(0);
    assert_eq!(
        (
            initial.selection,
            initial.kind,
            initial.generation,
            initial.revision
        ),
        (1, 0, 0, 1)
    );
    assert_eq!(vault_session_snapshot(0).revision, initial.revision);
    let payload = payload();
    crate::install_viewing_for_test(&payload);
    let base = vault_session_snapshot(0);
    assert_eq!((base.selection, base.hidden, base.kind), (2, 0, 1));
    assert!(base.revision > initial.revision && base.generation > 0);
    open_hidden(&payload);
    let hidden = vault_session_snapshot(0);
    assert_eq!((hidden.selection, hidden.hidden, hidden.kind), (2, 2, 2));
    assert!(hidden.revision > base.revision && hidden.generation > base.generation);
    let stale_read = metadata("revealAccount", &hidden, 1);
    assert_eq!(call(1, &stale_read).status, VaultNativeStatus::Ok);
    let close = crate::viewing_api::session::test_commands::session_command(
        session::test_commands::SESSION_CLOSE_REQUEST,
        100,
        0,
    );
    assert_eq!(close.status, VaultNativeStatus::Ok);
    let closing = vault_session_snapshot(0);
    assert_eq!(
        (closing.hidden, closing.kind, closing.generation),
        (3, 0, 0)
    );
    assert!(closing.revision > hidden.revision);
    assert_eq!(call(2, &stale_read).status, VaultNativeStatus::ViewingStale);
    for _ in 0..4 {
        let step = crate::viewing_api::session::test_commands::session_command(
            session::test_commands::SESSION_CLOSE_STEP,
            101,
            close.ticket,
        );
        if step.status == VaultNativeStatus::Ok {
            break;
        }
        assert_eq!(step.status, VaultNativeStatus::Pending);
    }
    let returned = vault_session_snapshot(0);
    assert_eq!((returned.hidden, returned.kind), (0, 1));
    assert!(returned.revision > closing.revision && returned.generation > hidden.generation);
    let fence = crate::viewing_api::lifecycle::tests::auto_lock_event(
        lifecycle::LIFECYCLE_LOCK_NOW,
        102,
        1,
        0,
    );
    assert_eq!(fence.lock, 1);
    let locking = vault_session_snapshot(0);
    assert_eq!((locking.selection, locking.kind), (4, 0));
    assert!(locking.revision > returned.revision);
}

#[test]
fn only_successful_start_binds_and_the_exact_scan_successor_transfers() {
    let _serial = crate::global_c_abi_test_guard();
    crate::install_viewing_for_test(&payload());
    let snapshot = vault_session_snapshot(0);
    let start = metadata("startUnifiedScan", &snapshot, 1);
    let read = metadata("readSelectedScanState", &snapshot, 1);
    assert_eq!(call(1, &start).status, VaultNativeStatus::Ok);
    assert_eq!(call(1, &read).status, VaultNativeStatus::ViewingStale);
    assert_eq!(call(2, &start).status, VaultNativeStatus::Ok);
    assert_eq!(call(1, &read).status, VaultNativeStatus::Ok);
    let mut transfer = metadata("acknowledgeSigningScanHidden", &snapshot, 1);
    transfer["reply"] = json!({"version":1,"id":hex::encode([1;32]),"ownerId":hex::encode([2;32]),
        "phase":"reviewing","outcome":"reviewed"});
    let mut wrong = transfer.clone();
    wrong["reply"]["id"] = json!(hex::encode([9; 32]));
    assert_eq!(call(2, &wrong).status, VaultNativeStatus::Ok);
    assert_eq!(
        call(1, &metadata("finishSharedSpend", &snapshot, 2)).status,
        VaultNativeStatus::ViewingStale
    );
    assert_eq!(call(2, &transfer).status, VaultNativeStatus::Ok);
    assert_eq!(call(1, &read).status, VaultNativeStatus::ViewingStale);
    assert_eq!(
        call(1, &metadata("finishSharedSpend", &snapshot, 2)).status,
        VaultNativeStatus::Ok
    );
    let mut wrong_echo = metadata("finishSharedSpend", &snapshot, 2);
    wrong_echo["contextKind"] = json!("passphrase");
    assert_eq!(call(1, &wrong_echo).status, VaultNativeStatus::ViewingStale);
}

#[test]
fn all_contextual_method_variants_share_the_same_owner_policy() {
    let _serial = crate::global_c_abi_test_guard();
    crate::install_viewing_for_test(&payload());
    let snapshot = vault_session_snapshot(0);
    for start in [
        "revealAccount",
        "revealReceiveAddress",
        "revealQuantumSafeAccount",
        "startUnifiedScan",
        "startSigningScan",
        "startVaultAddressScan",
    ] {
        assert_eq!(call(2, &metadata(start, &snapshot, 3)).required, 1);
        for read in [
            "readAccountReveal",
            "adoptUnifiedScan",
            "readSelectedScanState",
            "consumeSelectedScanState",
            "acknowledgeSigningScanHidden",
            "finishSharedSpend",
            "sharedSpendResponseFrame",
            "redisplaySharedSpendResponse",
            "verifyVaultAddress",
        ] {
            assert_eq!(
                call(1, &metadata(read, &snapshot, 3)).status,
                VaultNativeStatus::Ok
            );
            assert_eq!(
                call(1, &metadata(read, &snapshot, 4)).status,
                VaultNativeStatus::ViewingStale
            );
        }
    }
}

#[test]
fn native_fault_is_sticky_and_public_methods_remain_available() {
    let _serial = crate::global_c_abi_test_guard();
    crate::install_viewing_for_test(&payload());
    let prior = vault_session_snapshot(0);
    let fault = vault_session_snapshot(1);
    assert_eq!((fault.fault, fault.kind), (1, 0));
    assert!(fault.revision > prior.revision);
    assert_eq!(vault_session_snapshot(0).fault, 1);
    assert_eq!(
        call(1, &metadata("revealAccount", &prior, 1)).status,
        VaultNativeStatus::ViewingStale
    );
    assert_eq!(call(1, &json!({"method":"vaultInventory"})).required, 0);
    let poisoned = catch_unwind(|| {
        let _guard = owner().lock().unwrap();
        panic!("test-only poison");
    });
    assert!(poisoned.is_err());
    assert_eq!(call(1, &json!({"method":"vaultInventory"})).required, 0);
    assert_eq!(
        vault_session_snapshot(0).status,
        VaultNativeStatus::Internal
    );
}

#[test]
fn unavailable_os_inventory_revokes_echo_until_verified_occupied_observation() {
    let _serial = crate::global_c_abi_test_guard();
    crate::install_viewing_for_test(&payload());
    let bound = vault_privacy_transition(1, 0, 2 | 512, 0, 0, 0);
    let selected = vault_session_snapshot(0);
    assert_eq!(selected.kind, 1);
    assert_eq!(
        vault_privacy_transition(3, bound.owner, 3, 0, 0, 0).status,
        VaultNativeStatus::Ok
    );
    let unavailable = vault_session_snapshot(0);
    assert_eq!((unavailable.kind, unavailable.fault), (0, 0));
    assert_eq!(
        call(1, &metadata("revealAccount", &selected, 1)).status,
        VaultNativeStatus::ViewingStale
    );
    assert_eq!(
        vault_privacy_transition(3, bound.owner, 2, 0, 0, 0).status,
        VaultNativeStatus::Ok
    );
    let restored = vault_session_snapshot(0);
    assert_eq!(restored.kind, selected.kind);
    assert_eq!(restored.generation, selected.generation);
    assert!(restored.revision > unavailable.revision);
}

#[test]
fn bounds_and_revision_exhaustion_never_publish_a_reset_revision() {
    let _serial = crate::global_c_abi_test_guard();
    assert_eq!(std::mem::size_of::<VaultSessionSnapshotResult>(), 40);
    assert_eq!(
        std::mem::offset_of!(VaultSessionSnapshotResult, revision),
        16
    );
    assert_eq!(std::mem::offset_of!(VaultSessionSnapshotResult, kind), 32);
    assert_eq!(std::mem::size_of::<VaultWalletContextCheckResult>(), 24);
    assert_eq!(
        std::mem::offset_of!(VaultWalletContextCheckResult, generation),
        16
    );
    assert_eq!(
        vault_session_snapshot(2).status,
        VaultNativeStatus::InvalidInput
    );
    let prior = vault_session_snapshot(0).revision;
    assert_eq!(
        call(0, &json!({"method":"vaultInventory"})).status,
        VaultNativeStatus::InvalidInput
    );
    assert_eq!(
        call(
            1,
            &json!({"method":"vaultInventory","privatePayload":"forbidden"})
        )
        .status,
        VaultNativeStatus::InvalidInput
    );
    assert_eq!(vault_session_snapshot(0).revision, prior);
    {
        let mut owner = owner().lock().unwrap();
        owner.lifecycle.presentation.revision = i64::MAX as u64;
        owner.lifecycle.presentation.previous = None;
    }
    let exhausted = vault_session_snapshot(0);
    assert_eq!(exhausted.status, VaultNativeStatus::Internal);
    assert_eq!(exhausted.revision, 0);
    assert!(
        owner()
            .lock()
            .unwrap()
            .lifecycle
            .session_control
            .cleanup_faulted()
    );
}
