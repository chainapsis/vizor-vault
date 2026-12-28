use super::super::lifecycle::LIFECYCLE_LOCK_NOW;
use super::super::session::test_commands::{SESSION_LOCK_CLAIM, SESSION_LOCK_STEP};
use super::*;

fn number(value: &serde_json::Value, key: &str) -> u64 {
    value[key].as_u64().unwrap()
}

fn tuple(value: &serde_json::Value) -> Tuple {
    Tuple {
        cover: number(value, "coverEpoch"),
        selection: number(value, "selectionEpoch"),
        state: State::from_wire(number(value, "state") as u32).unwrap(),
    }
}

fn packet(value: &VaultPrivacyCoverResult) -> Vec<u8> {
    let mut bytes = Vec::new();
    bytes.extend_from_slice(&(value.status as u32).to_be_bytes());
    bytes.extend_from_slice(&value.reply.to_be_bytes());
    bytes.extend_from_slice(&value.owner.to_be_bytes());
    bytes.extend_from_slice(&value.cover_epoch.to_be_bytes());
    bytes.extend_from_slice(&value.selection_epoch.to_be_bytes());
    bytes.extend_from_slice(&value.state.to_be_bytes());
    bytes.extend_from_slice(&value.flags.to_be_bytes());
    bytes
}

#[test]
fn shared_event_sequences_match_tuple_and_native_packet_contract() {
    let fixture: serde_json::Value = serde_json::from_str(include_str!(
        "../../../../../fixtures/mobile/privacy-cover-transitions.json"
    ))
    .unwrap();
    assert_eq!(fixture["schema"], "vizor.privacy-cover-transitions.v1");
    assert_eq!(std::mem::size_of::<VaultPrivacyCoverResult>(), 40);
    for case in fixture["cases"].as_array().unwrap() {
        let mut cover = PrivacyCover::default();
        for row in case["steps"].as_array().unwrap() {
            let event = number(row, "event") as u32;
            assert_eq!(
                number(row, "owner"),
                if event == BIND { 0 } else { cover.owner }
            );
            let candidate = (!row["candidate"].is_null()).then(|| tuple(&row["candidate"]));
            let state = State::from_wire(number(row, "resolvedState") as u32).unwrap();
            let allowed = row["policySafe"].as_bool().unwrap();
            let (reply, effects) = cover
                .apply(
                    event,
                    number(row, "facts") as u32,
                    state,
                    allowed,
                    candidate,
                    None,
                )
                .unwrap();
            let actual = cover.result(reply, effects, allowed);
            let expected = &row["expected"];
            assert_eq!(
                actual.reply,
                number(expected, "reply") as u32,
                "{}",
                case["id"]
            );
            assert_eq!(actual.owner, number(expected, "owner"), "{}", case["id"]);
            assert_eq!(
                actual.cover_epoch,
                number(expected, "coverEpoch"),
                "{}",
                case["id"]
            );
            assert_eq!(
                actual.selection_epoch,
                number(expected, "selectionEpoch"),
                "{}",
                case["id"]
            );
            assert_eq!(
                actual.state,
                number(expected, "state") as u32,
                "{}",
                case["id"]
            );
            assert_eq!(
                actual.flags,
                number(expected, "flags") as u32,
                "{}",
                case["id"]
            );
            assert_eq!(
                hex::encode(packet(&actual)),
                row["packetHex"].as_str().unwrap(),
                "{}",
                case["id"]
            );
        }
    }
}

fn call(
    event: u32,
    owner: u64,
    facts: u32,
    candidate: Option<&VaultPrivacyCoverResult>,
) -> VaultPrivacyCoverResult {
    vault_privacy_transition(
        event,
        owner,
        facts,
        candidate.map_or(0, |value| value.cover_epoch),
        candidate.map_or(0, |value| value.selection_epoch),
        candidate.map_or(0, |value| value.state),
    )
}

#[test]
fn state_is_derived_from_rust_lock_and_os_inventory_not_an_open_hint() {
    let _serial = crate::global_c_abi_test_guard();
    let bound = call(BIND, 0, 2 | ATTACH, None);
    assert_eq!(bound.status, VaultNativeStatus::Ok);
    assert_eq!(bound.state, State::Locked as u32);
    // Occupied storage cannot authorize Open; only the selected Rust owner can.
    let observed = call(OBSERVE, bound.owner, 2, None);
    assert_eq!(observed.state, State::Locked as u32);
    let lock = crate::viewing_api::session::test_commands::session_command(2, 0, 0);
    assert_eq!(lock.status, VaultNativeStatus::Ok);
    let locking = call(PROTECT, bound.owner, 2, None);
    assert_eq!(locking.state, State::LockUnconfirmed as u32);
    let fault = call(OBSERVE, bound.owner, NATIVE_FAULT, None);
    assert_eq!(fault.state, State::Unavailable as u32);
    assert!(
        owner()
            .lock()
            .unwrap()
            .lifecycle
            .session_control
            .lock_pending()
    );
}

#[test]
fn auto_lock_expiry_invalidates_the_covered_frame_before_native_delivery() {
    use super::super::lifecycle::*;
    let _serial = crate::global_c_abi_test_guard();
    let covered = call(BIND, 0, 2 | ATTACH, None);
    crate::viewing_api::lifecycle::tests::auto_lock_event(LIFECYCLE_BACKGROUND, 1_000, 1, 30);
    assert_eq!(
        crate::viewing_api::lifecycle::tests::auto_lock_event(LIFECYCLE_ACTIVE, 31_000, 1, 0).lock,
        1
    );
    let late = call(
        READY,
        covered.owner,
        OS_SAFE | SURFACES_SAFE,
        Some(&covered),
    );
    assert_ne!(late.reply, Reply::Remove as u32);
    assert_ne!(late.flags & HELD, 0);
    let observed = call(PROTECT, covered.owner, 2, None);
    assert_eq!(observed.state, State::LockUnconfirmed as u32);
}

#[test]
fn late_window_cannot_release_or_cover_its_successor() {
    let _serial = crate::global_c_abi_test_guard();
    let old = call(BIND, 0, 2 | ATTACH, None);
    let permit = call(READY, old.owner, OS_SAFE | SURFACES_SAFE, Some(&old));
    assert_eq!(permit.reply, Reply::Remove as u32);
    let current = call(BIND, 0, 2 | ATTACH, None);
    assert_ne!(old.owner, current.owner);
    for event in [PROTECT, REMOVED, DETACH] {
        let late = call(
            event,
            old.owner,
            if event == REMOVED {
                DID_REMOVE | OS_SAFE | SURFACES_SAFE
            } else {
                0
            },
            (event == REMOVED).then_some(&old),
        );
        assert_eq!(late.status, VaultNativeStatus::ViewingStale);
        assert_eq!(late.owner, 0);
    }
    let snapshot = call(SNAPSHOT, current.owner, 0, None);
    assert_eq!(snapshot.cover_epoch, current.cover_epoch);
    assert_ne!(snapshot.flags & HELD, 0);
}

#[test]
fn failed_permission_delivery_releases_only_its_exact_pending_os_effect() {
    let _serial = crate::global_c_abi_test_guard();
    let old = call(BIND, 0, 2 | ATTACH, None);
    let first = call(READY, old.owner, OS_SAFE | SURFACES_SAFE, Some(&old));
    assert_eq!(first.reply, Reply::Remove as u32);
    delivery_failed(READY, &first);
    assert_eq!(
        call(READY, old.owner, OS_SAFE | SURFACES_SAFE, Some(&old)).reply,
        Reply::Remove as u32
    );
    let current = call(BIND, 0, 2 | ATTACH, None);
    assert_eq!(
        call(
            READY,
            current.owner,
            OS_SAFE | SURFACES_SAFE,
            Some(&current)
        )
        .reply,
        Reply::Remove as u32
    );
    delivery_failed(READY, &first);
    assert_eq!(
        call(
            READY,
            current.owner,
            OS_SAFE | SURFACES_SAFE,
            Some(&current)
        )
        .reply,
        Reply::Unsafe as u32
    );
    let finished = call(
        REMOVED,
        current.owner,
        DID_REMOVE | OS_SAFE | SURFACES_SAFE,
        Some(&current),
    );
    assert_eq!(finished.reply, Reply::Released as u32);
}

#[test]
fn overflow_keeps_the_native_plate_and_rejects_old_proof() {
    let mut cover = PrivacyCover::default();
    cover
        .apply(BIND, ATTACH, State::Open, true, None, None)
        .unwrap();
    let old = cover.current;
    cover.current.cover = MAX_EPOCH;
    let (_, effects) = cover
        .apply(PROTECT, FORCE, State::Open, true, None, None)
        .unwrap();
    assert_ne!(effects & INSTALL, 0);
    assert!(cover.held && cover.exhausted && !cover.attached);
    let (reply, _) = cover
        .apply(
            READY,
            OS_SAFE | SURFACES_SAFE,
            State::Open,
            true,
            Some(old),
            None,
        )
        .unwrap();
    assert_eq!(reply as u32, Reply::Unsafe as u32);
    let mut cover = PrivacyCover::default();
    cover
        .apply(BIND, ATTACH, State::Open, true, None, None)
        .unwrap();
    let old = cover.current;
    cover.held = false;
    cover.serial = MAX_EPOCH;
    let (reply, effects) = cover
        .apply(BIND, ATTACH, State::Open, true, None, None)
        .unwrap();
    assert_eq!(reply as u32, Reply::Unsafe as u32);
    assert_ne!(effects & INSTALL, 0);
    assert!(cover.held && cover.exhausted && !cover.attached);
    let (reply, _) = cover
        .apply(
            READY,
            OS_SAFE | SURFACES_SAFE,
            State::Open,
            true,
            Some(old),
            None,
        )
        .unwrap();
    assert_eq!(reply as u32, Reply::Unsafe as u32);
}

#[test]
fn malformed_commands_do_not_change_a_valid_window_proof() {
    let _serial = crate::global_c_abi_test_guard();
    let current = call(BIND, 0, 2 | ATTACH, None);
    for (event, facts) in [
        (0, 0),
        (11, 0),
        (PROTECT, ATTACH),
        (PROTECT, 1024),
        (OBSERVE, FORCE),
    ] {
        assert_eq!(
            call(event, current.owner, facts, None).status,
            VaultNativeStatus::InvalidInput
        );
    }
    let snapshot = call(SNAPSHOT, current.owner, 0, None);
    assert_eq!(snapshot.cover_epoch, current.cover_epoch);
    assert_eq!(snapshot.selection_epoch, current.selection_epoch);
}

#[test]
fn each_managed_lock_retires_privacy_selection_once_across_native_event_sequences() {
    let _serial = crate::global_c_abi_test_guard();
    use vizor_vault_store::native_vault::{VaultDraft, WORD_COUNT};
    let mut words = Zeroizing::new([0_u16; WORD_COUNT]);
    words[23] = 102;
    let record = VaultDraft::restore_for_network(words.as_slice(), NetworkId::Mainnet)
        .unwrap()
        .complete_restore()
        .unwrap()
        .protected_payload()
        .unwrap();
    let mut failures = Vec::new();
    for (platform, painted, background) in [
        ("ios", false, false),
        ("ios", true, false),
        ("android", false, false),
        ("android", true, false),
        ("ios", false, true),
        ("ios", true, true),
        ("android", false, true),
        ("android", true, true),
    ] {
        crate::install_viewing_for_test(record.as_slice());
        let open = call(BIND, 0, 2 | ATTACH, None);
        assert_eq!(open.status, VaultNativeStatus::Ok);
        assert_eq!(
            call(READY, open.owner, OS_SAFE | SURFACES_SAFE, Some(&open)).reply,
            Reply::Remove as u32
        );
        assert_eq!(
            call(
                REMOVED,
                open.owner,
                OS_SAFE | SURFACES_SAFE | DID_REMOVE,
                Some(&open)
            )
            .reply,
            Reply::Released as u32
        );
        // A second Lock while already locked is still a distinct native request.
        for attempt in 0..2 {
            let before = call(SNAPSHOT, open.owner, 0, None);
            if background {
                assert_eq!(
                    crate::viewing_api::lifecycle::tests::auto_lock_event(
                        LIFECYCLE_LOCK_NOW,
                        0,
                        1,
                        0
                    )
                    .lock,
                    1
                );
                call(PROTECT, open.owner, SELECTION_RETIRED, None);
            }
            let claim = crate::viewing_api::session::test_commands::session_command(
                SESSION_LOCK_CLAIM,
                0,
                0,
            );
            assert_eq!(claim.status, VaultNativeStatus::Ok);
            if !painted {
                let facts = if platform == "android" {
                    SELECTION_RETIRED
                } else {
                    0
                };
                call(PROTECT, open.owner, facts, None);
            }
            assert_eq!(
                crate::viewing_api::session::test_commands::session_command(
                    SESSION_LOCK_STEP,
                    50,
                    claim.ticket
                )
                .status,
                VaultNativeStatus::Ok
            );
            let settled = call(
                if painted && !background {
                    SETTLE
                } else if platform == "android" {
                    OBSERVE
                } else {
                    PROTECT
                },
                open.owner,
                2 | OS_SAFE | SURFACES_SAFE,
                None,
            );
            assert_eq!(settled.state, State::Locked as u32);
            if painted && !background {
                assert_eq!(settled.flags & (PUBLISH | INSTALL | HELD), PUBLISH);
            }
            if settled.selection_epoch != before.selection_epoch + 1 {
                failures.push(format!(
                    "{platform} painted={painted} background={background} attempt={attempt}: {} -> {}",
                    before.selection_epoch, settled.selection_epoch
                ));
            }
            let repeated = call(OBSERVE, open.owner, 2 | OS_SAFE | SURFACES_SAFE, None);
            assert_eq!(repeated.selection_epoch, settled.selection_epoch);
            // Delayed frame acknowledgements inside 100 ms cannot retire again.
            call(READY, open.owner, OS_SAFE | SURFACES_SAFE, Some(&before));
            assert_eq!(
                call(SNAPSHOT, open.owner, 0, None).selection_epoch,
                settled.selection_epoch
            );
            if settled.flags & HELD != 0 {
                let permit = call(READY, open.owner, OS_SAFE | SURFACES_SAFE, Some(&settled));
                assert_eq!(permit.reply, Reply::Remove as u32);
                assert_eq!(
                    call(
                        REMOVED,
                        open.owner,
                        OS_SAFE | SURFACES_SAFE | DID_REMOVE,
                        Some(&permit)
                    )
                    .reply,
                    Reply::Released as u32
                );
            }
        }
    }
    assert!(failures.is_empty(), "{}", failures.join("; "));
}

#[test]
fn deferred_inventory_holds_cover_until_observation_and_republishes_confirmed_unavailable() {
    let _serial = crate::global_c_abi_test_guard();
    for (observed_bits, expected_state) in [
        (INVENTORY_EMPTY, State::Empty),
        (INVENTORY_OCCUPIED, State::Locked),
        (INVENTORY_UNAVAILABLE, State::Unavailable),
    ] {
        *owner().lock().unwrap() = ViewingOwner::default();
        let bound = call(
            BIND,
            0,
            INVENTORY_DEFERRED | ATTACH | OS_SAFE | SURFACES_SAFE,
            None,
        );
        assert_eq!(bound.status, VaultNativeStatus::Ok);
        assert_eq!(bound.state, State::Unavailable as u32);
        assert_ne!(bound.flags & HELD, 0);
        assert_eq!(
            bound.flags & RELEASABLE,
            0,
            "unobserved deferred inventory must never be releasable"
        );

        let blocked = call(READY, bound.owner, OS_SAFE | SURFACES_SAFE, Some(&bound));
        assert_eq!(blocked.reply, Reply::Unsafe as u32);
        assert_ne!(blocked.flags & HELD, 0);
        assert_eq!(blocked.flags & RELEASABLE, 0);

        let forged_remove = call(
            REMOVED,
            bound.owner,
            DID_REMOVE | OS_SAFE | SURFACES_SAFE,
            Some(&bound),
        );
        assert_eq!(forged_remove.reply, Reply::Unsafe as u32);
        assert_ne!(forged_remove.flags & HELD, 0);

        let observed = call(OBSERVE, bound.owner, observed_bits, None);
        assert_eq!(observed.status, VaultNativeStatus::Ok);
        assert_eq!(observed.state, expected_state as u32);
        assert!(observed.cover_epoch > bound.cover_epoch);
        assert_ne!(observed.flags & (HELD | PUBLISH | RELEASABLE), 0);
        assert_eq!(
            observed.flags & (HELD | PUBLISH | RELEASABLE),
            HELD | PUBLISH | RELEASABLE
        );

        // Duplicate identical observation coalesces without bumping cover_epoch again.
        let duplicate = call(OBSERVE, bound.owner, observed_bits, None);
        assert_eq!(duplicate.cover_epoch, observed.cover_epoch);
        assert_eq!(duplicate.flags & PUBLISH, 0);

        let stale = call(READY, bound.owner, OS_SAFE | SURFACES_SAFE, Some(&bound));
        assert_eq!(stale.reply, Reply::Stale as u32);
        assert_ne!(stale.flags & HELD, 0);

        let permit = call(READY, bound.owner, OS_SAFE | SURFACES_SAFE, Some(&observed));
        assert_eq!(permit.reply, Reply::Remove as u32);
        let released = call(
            REMOVED,
            bound.owner,
            DID_REMOVE | OS_SAFE | SURFACES_SAFE,
            Some(&observed),
        );
        assert_eq!(released.reply, Reply::Released as u32);
        assert_eq!(released.flags & HELD, 0);
    }

    // Confirmed native fault remains immediately releasable as public guidance
    // even before storage inventory has been observed.
    *owner().lock().unwrap() = ViewingOwner::default();
    let faulted = call(
        BIND,
        0,
        INVENTORY_DEFERRED | NATIVE_FAULT | ATTACH | OS_SAFE | SURFACES_SAFE,
        None,
    );
    assert_eq!(faulted.state, State::Unavailable as u32);
    assert_ne!(faulted.flags & RELEASABLE, 0);
    assert_eq!(
        call(
            READY,
            faulted.owner,
            NATIVE_FAULT | OS_SAFE | SURFACES_SAFE,
            Some(&faulted)
        )
        .reply,
        Reply::Remove as u32
    );
}
