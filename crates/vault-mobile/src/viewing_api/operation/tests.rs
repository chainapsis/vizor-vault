use super::*;

fn policy(enrolled: bool, signing_policy: u32) -> PolicyState {
    PolicyState {
        enrolled,
        signing_policy,
    }
}

#[test]
fn biometric_decision_matrix_for_every_purpose_and_policy() {
    for purpose in [
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_SIGNING,
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_ACCOUNT,
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_PHRASE,
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_UNLOCK,
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_DELETE,
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_NONE,
    ] {
        assert!(!requires_biometric(
            purpose,
            policy(false, VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL)
        ));
    }
    assert!(!requires_biometric(
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_SIGNING,
        policy(true, VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL)
    ));
    assert!(!requires_biometric(
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_ACCOUNT,
        policy(true, VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL)
    ));
    for purpose in [
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_PHRASE,
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_UNLOCK,
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_DELETE,
    ] {
        assert!(requires_biometric(
            purpose,
            policy(true, VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL)
        ));
    }
    for purpose in [
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_SIGNING,
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_ACCOUNT,
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_PHRASE,
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_UNLOCK,
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_DELETE,
    ] {
        assert!(requires_biometric(
            purpose,
            policy(true, VAULT_CREDENTIAL_SIGNING_POLICY_THEN_BIOMETRICS)
        ));
    }
    assert!(!requires_biometric(
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_NONE,
        policy(true, VAULT_CREDENTIAL_SIGNING_POLICY_THEN_BIOMETRICS)
    ));
}

#[test]
fn policy_decode_rejects_unknown_or_inconsistent_states() {
    assert_eq!(
        PolicyState::decode(&[0, 1]),
        Some(policy(false, VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL))
    );
    assert_eq!(
        PolicyState::decode(&[1, 1]),
        Some(policy(true, VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL))
    );
    assert_eq!(
        PolicyState::decode(&[1, 2]),
        Some(policy(
            true,
            VAULT_CREDENTIAL_SIGNING_POLICY_THEN_BIOMETRICS
        ))
    );
    for bad in [
        &[][..],
        &[0][..],
        &[0, 2][..],
        &[2, 1][..],
        &[1, 0][..],
        &[1, 3][..],
        &[0, 1, 0][..],
    ] {
        assert!(PolicyState::decode(bad).is_none(), "{bad:?}");
    }
}

#[test]
fn snapshot_prompt_and_work_geometry_and_no_secret_fields() {
    assert_eq!(std::mem::size_of::<VaultCredentialSnapshot>(), 24);
    assert_eq!(std::mem::offset_of!(VaultCredentialSnapshot, ticket), 0);
    assert_eq!(std::mem::offset_of!(VaultCredentialSnapshot, action), 8);
    assert_eq!(std::mem::offset_of!(VaultCredentialSnapshot, revision), 12);
    assert_eq!(std::mem::offset_of!(VaultCredentialSnapshot, outcome), 16);
    assert_eq!(std::mem::size_of::<VaultCredentialPrompt>(), 24);
    assert_eq!(std::mem::size_of::<VaultCredentialWork>(), 32);
    let snapshot = VaultCredentialSnapshot {
        ticket: 7,
        action: VAULT_CREDENTIAL_ACTION_PROMPT,
        revision: 3,
        outcome: VAULT_CREDENTIAL_OUTCOME_NONE,
    };
    let debug = format!("{snapshot:?}");
    assert!(!debug.contains("012345"));
    assert!(!debug.contains("password"));
}

#[test]
fn second_prompt_token_generation_replaces_the_first_and_submit_is_one_use() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = crate::vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_ne!(ticket, 0);
    let root = vault_store::multi_wallet::RootRecord::generate()
        .unwrap()
        .protected_record()
        .unwrap();
    let result = unsafe {
        vault_credential_begin(
            ticket,
            VAULT_CREDENTIAL_KIND_UNLOCK,
            VAULT_CREDENTIAL_PURPOSE_UNLOCK,
            0,
            VAULT_CREDENTIAL_METHOD_PIN,
            std::ptr::null(),
            0,
            std::ptr::null(),
            0,
            1_000,
            1,
            0,
            [1u8; 24].as_ptr(),
            24,
        )
    };
    assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    let snap = vault_credential_snapshot(ticket);
    assert_eq!(snap.action, VAULT_CREDENTIAL_ACTION_PROMPT);
    let _ = root;
    let mut first = [0u8; 32];
    assert_eq!(
        unsafe { vault_credential_token(ticket, first.as_mut_ptr()) },
        VaultNativeStatus::Ok
    );
    let mut second = [0u8; 32];
    assert_eq!(
        unsafe { vault_credential_token(ticket, second.as_mut_ptr()) },
        VaultNativeStatus::Ok
    );
    assert_ne!(first, second);
    let stale = unsafe { vault_credential_submit(ticket, first.as_ptr(), first.len(), 1_000) };
    assert_eq!(stale.reply, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
    assert_eq!(
        vault_credential_snapshot(ticket).action,
        VAULT_CREDENTIAL_ACTION_PROMPT
    );
    let accepted = unsafe { vault_credential_submit(ticket, second.as_ptr(), second.len(), 1_000) };
    assert_eq!(accepted.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(
        vault_credential_snapshot(ticket).action,
        VAULT_CREDENTIAL_ACTION_PROMPT
    );
    let replay = unsafe { vault_credential_submit(ticket, second.as_ptr(), second.len(), 1_000) };
    assert_eq!(replay.reply, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
    let _ = vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, 1_000);
    let _ = crate::vault_work_end(ticket);
}

#[test]
fn purpose_and_kind_matrix_accepts_only_supported_pairs() {
    assert_eq!(
        initial_prompt_purpose(
            VAULT_CREDENTIAL_KIND_UNLOCK,
            VAULT_CREDENTIAL_PURPOSE_UNLOCK
        ),
        Some(VAULT_CREDENTIAL_PURPOSE_UNLOCK)
    );
    assert_eq!(
        initial_prompt_purpose(
            VAULT_CREDENTIAL_KIND_DELETE,
            VAULT_CREDENTIAL_PURPOSE_DELETE
        ),
        Some(VAULT_CREDENTIAL_PURPOSE_DELETE)
    );
    for purpose in [
        VAULT_CREDENTIAL_PURPOSE_SET,
        VAULT_CREDENTIAL_PURPOSE_CONFIRM,
    ] {
        assert_eq!(
            initial_prompt_purpose(VAULT_CREDENTIAL_KIND_SETUP, purpose),
            Some(VAULT_CREDENTIAL_PURPOSE_SET)
        );
    }
    for kind in [
        VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL,
        VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL,
        VAULT_CREDENTIAL_KIND_PHRASE_VIEW,
    ] {
        assert_eq!(
            initial_prompt_purpose(kind, VAULT_CREDENTIAL_PURPOSE_AUTHORIZE),
            Some(VAULT_CREDENTIAL_PURPOSE_AUTHORIZE)
        );
        for purpose in [
            VAULT_CREDENTIAL_PURPOSE_UNLOCK,
            VAULT_CREDENTIAL_PURPOSE_CURRENT,
            VAULT_CREDENTIAL_PURPOSE_SET,
            VAULT_CREDENTIAL_PURPOSE_CONFIRM,
            VAULT_CREDENTIAL_PURPOSE_DELETE,
        ] {
            assert_eq!(initial_prompt_purpose(kind, purpose), None);
        }
    }
    for purpose in [
        VAULT_CREDENTIAL_PURPOSE_UNLOCK,
        VAULT_CREDENTIAL_PURPOSE_CURRENT,
        VAULT_CREDENTIAL_PURPOSE_SET,
        VAULT_CREDENTIAL_PURPOSE_CONFIRM,
        VAULT_CREDENTIAL_PURPOSE_DELETE,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
    ] {
        assert_eq!(
            initial_prompt_purpose(VAULT_CREDENTIAL_KIND_UNLOCK, purpose),
            (purpose == VAULT_CREDENTIAL_PURPOSE_UNLOCK).then_some(VAULT_CREDENTIAL_PURPOSE_UNLOCK)
        );
        assert_eq!(
            initial_prompt_purpose(VAULT_CREDENTIAL_KIND_DELETE, purpose),
            (purpose == VAULT_CREDENTIAL_PURPOSE_DELETE).then_some(VAULT_CREDENTIAL_PURPOSE_DELETE)
        );
    }
}

fn flow_steps_fixture() -> serde_json::Value {
    use serde_json::json;
    let events = vec![
        json!({"number": LIFECYCLE_CREDENTIAL_BEGIN, "name": "CREDENTIAL_BEGIN", "handler": "credential"}),
        json!({"number": LIFECYCLE_CREDENTIAL_SUBMIT, "name": "CREDENTIAL_SUBMIT", "handler": "credential"}),
        json!({"number": LIFECYCLE_CREDENTIAL_PROMPT_DONE, "name": "CREDENTIAL_PROMPT_DONE", "handler": "credential"}),
        json!({"number": LIFECYCLE_CREDENTIAL_WORK_DONE, "name": "CREDENTIAL_WORK_DONE", "handler": "credential"}),
        json!({"number": LIFECYCLE_CREDENTIAL_CANCEL, "name": "CREDENTIAL_CANCEL", "handler": "credential"}),
        json!({"number": LIFECYCLE_CREDENTIAL_REVOKE, "name": "CREDENTIAL_REVOKE", "handler": "credential"}),
        json!({"number": LIFECYCLE_CREDENTIAL_BIOMETRIC_DONE, "name": "CREDENTIAL_BIOMETRIC_DONE", "handler": "credential"}),
    ];
    let actions = vec![
        json!({"name": "PROMPT", "bit": 0, "value": VAULT_CREDENTIAL_ACTION_PROMPT}),
        json!({"name": "ROOT_READ", "bit": 1, "value": VAULT_CREDENTIAL_ACTION_ROOT_READ}),
        json!({"name": "POLICY_READ", "bit": 2, "value": VAULT_CREDENTIAL_ACTION_POLICY_READ}),
        json!({"name": "COUNTER_WRITE", "bit": 3, "value": VAULT_CREDENTIAL_ACTION_PROBE}),
        json!({"name": "PROBE", "bit": 4, "value": VAULT_CREDENTIAL_ACTION_PROBE}),
        json!({"name": "SETTLEMENT_CHECKPOINT", "bit": 5, "value": VAULT_CREDENTIAL_ACTION_POLICY_READ}),
        json!({"name": "BIOMETRIC", "bit": 6, "value": VAULT_CREDENTIAL_ACTION_BIOMETRIC}),
        json!({"name": "RETIRE_BIOMETRIC", "bit": 7, "value": VAULT_CREDENTIAL_ACTION_RETIRE_BIOMETRIC}),
        json!({"name": "COMMIT", "bit": 8, "value": VAULT_CREDENTIAL_ACTION_COMMIT}),
        json!({"name": "ACK", "bit": 9, "value": VAULT_CREDENTIAL_ACTION_ACK}),
        json!({"name": "CANCEL", "bit": 10, "value": VAULT_CREDENTIAL_ACTION_CANCEL}),
    ];
    let work = vec![
        json!({"name": "NONE", "value": VAULT_CREDENTIAL_WORK_NONE, "bytes": 0}),
        json!({"name": "ROOT_READ", "value": VAULT_CREDENTIAL_WORK_ROOT_READ, "bytes": 64}),
        json!({"name": "POLICY_READ", "value": VAULT_CREDENTIAL_WORK_POLICY_READ, "bytes": 2}),
        json!({"name": "COUNTER_WRITE", "value": VAULT_CREDENTIAL_WORK_POLICY_READ, "bytes": 128}),
        json!({"name": "SETTLEMENT_CHECKPOINT", "value": VAULT_CREDENTIAL_WORK_ROOT_READ, "bytes": 128}),
        json!({"name": "BIOMETRIC_RETIRE", "value": VAULT_CREDENTIAL_WORK_BIOMETRIC_RETIRE, "bytes": 0}),
    ];
    let step = |event: &str,
                action: u32,
                revision: u32,
                outcome: u32,
                work: u32,
                effects: &[&str]| {
        json!({
            "event": event,
            "facts": 1,
            "effects": effects,
            "snapshot": {"ticket": 1, "action": action, "revision": revision, "outcome": outcome},
            "work": work,
        })
    };
    json!({
        "schema": "vault.flow-steps.v1",
        "syntheticOnly": true,
        "effectBits": [
            {"name": "CREDENTIAL_CHANGED", "bit": 30, "value": LIFECYCLE_EFFECT_CREDENTIAL_CHANGED},
        ],
        "events": events,
        "actions": actions,
        "work": work,
        "flows": [
            {
                "name": "credential.phrase",
                "kind": VAULT_CREDENTIAL_KIND_PHRASE_VIEW,
                "purpose": VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
                "steps": [
                    step("CREDENTIAL_BEGIN", VAULT_CREDENTIAL_ACTION_POLICY_READ, 1, VAULT_CREDENTIAL_OUTCOME_NONE, VAULT_CREDENTIAL_WORK_POLICY_READ, &["CREDENTIAL_CHANGED"]),
                    step("CREDENTIAL_WORK_DONE", VAULT_CREDENTIAL_ACTION_ROOT_READ, 2, VAULT_CREDENTIAL_OUTCOME_NONE, VAULT_CREDENTIAL_WORK_ROOT_READ, &["CREDENTIAL_CHANGED"]),
                    step("CREDENTIAL_WORK_DONE", VAULT_CREDENTIAL_ACTION_PROMPT, 3, VAULT_CREDENTIAL_OUTCOME_NONE, VAULT_CREDENTIAL_WORK_NONE, &["CREDENTIAL_CHANGED"]),
                    step("CREDENTIAL_SUBMIT", VAULT_CREDENTIAL_ACTION_PROBE, 4, VAULT_CREDENTIAL_OUTCOME_NONE, VAULT_CREDENTIAL_WORK_POLICY_READ, &["CREDENTIAL_CHANGED"]),
                    step("CREDENTIAL_WORK_DONE", VAULT_CREDENTIAL_ACTION_PROBE, 5, VAULT_CREDENTIAL_OUTCOME_NONE, VAULT_CREDENTIAL_WORK_NONE, &["CREDENTIAL_CHANGED"]),
                    step("CREDENTIAL_WORK_DONE", VAULT_CREDENTIAL_ACTION_POLICY_READ, 6, VAULT_CREDENTIAL_OUTCOME_NONE, VAULT_CREDENTIAL_WORK_ROOT_READ, &["CREDENTIAL_CHANGED"]),
                    step("CREDENTIAL_WORK_DONE", VAULT_CREDENTIAL_ACTION_BIOMETRIC, 7, VAULT_CREDENTIAL_OUTCOME_NONE, VAULT_CREDENTIAL_WORK_NONE, &["CREDENTIAL_CHANGED"]),
                    step("CREDENTIAL_BIOMETRIC_DONE", VAULT_CREDENTIAL_ACTION_COMMIT, 8, VAULT_CREDENTIAL_OUTCOME_NONE, VAULT_CREDENTIAL_WORK_NONE, &["CREDENTIAL_CHANGED"]),
                    step("CREDENTIAL_COMMIT", VAULT_CREDENTIAL_ACTION_ACK, 9, VAULT_CREDENTIAL_OUTCOME_NONE, VAULT_CREDENTIAL_WORK_NONE, &["CREDENTIAL_CHANGED"]),
                    step("CREDENTIAL_ACKNOWLEDGE", 0, 10, VAULT_CREDENTIAL_OUTCOME_COMPLETED, VAULT_CREDENTIAL_WORK_NONE, &["CREDENTIAL_CHANGED"]),
                    step("CREDENTIAL_ACK", 0, 10, VAULT_CREDENTIAL_OUTCOME_COMPLETED, VAULT_CREDENTIAL_WORK_NONE, &[]),
                ],
            },
            {
                "name": "credential.setup",
                "kind": VAULT_CREDENTIAL_KIND_SETUP,
                "purpose": VAULT_CREDENTIAL_PURPOSE_SET,
                "steps": [
                    step("CREDENTIAL_BEGIN", VAULT_CREDENTIAL_ACTION_ROOT_READ, 1, VAULT_CREDENTIAL_OUTCOME_NONE, VAULT_CREDENTIAL_WORK_ROOT_READ, &["CREDENTIAL_CHANGED"]),
                    step("CREDENTIAL_WORK_DONE", VAULT_CREDENTIAL_ACTION_PROMPT, 2, VAULT_CREDENTIAL_OUTCOME_NONE, VAULT_CREDENTIAL_WORK_NONE, &["CREDENTIAL_CHANGED"]),
                    step("CREDENTIAL_SUBMIT", VAULT_CREDENTIAL_ACTION_PROMPT, 3, VAULT_CREDENTIAL_OUTCOME_NONE, VAULT_CREDENTIAL_WORK_NONE, &["CREDENTIAL_CHANGED"]),
                    step("CREDENTIAL_CANCEL", 0, 4, VAULT_CREDENTIAL_OUTCOME_CANCELLED, VAULT_CREDENTIAL_WORK_NONE, &["CREDENTIAL_CHANGED"]),
                ],
            },
            {
                "name": "credential.signing-approval",
                "kind": VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL,
                "purpose": VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
                "steps": [
                    step("CREDENTIAL_BEGIN", VAULT_CREDENTIAL_ACTION_POLICY_READ, 1, VAULT_CREDENTIAL_OUTCOME_NONE, VAULT_CREDENTIAL_WORK_POLICY_READ, &["CREDENTIAL_CHANGED"]),
                    step("CREDENTIAL_WORK_DONE", VAULT_CREDENTIAL_ACTION_ROOT_READ, 2, VAULT_CREDENTIAL_OUTCOME_NONE, VAULT_CREDENTIAL_WORK_ROOT_READ, &["CREDENTIAL_CHANGED"]),
                    step("CREDENTIAL_WORK_DONE", VAULT_CREDENTIAL_ACTION_PROMPT, 3, VAULT_CREDENTIAL_OUTCOME_NONE, VAULT_CREDENTIAL_WORK_NONE, &["CREDENTIAL_CHANGED"]),
                    step("CREDENTIAL_CANCEL", 0, 4, VAULT_CREDENTIAL_OUTCOME_CANCELLED, VAULT_CREDENTIAL_WORK_NONE, &["CREDENTIAL_CHANGED"]),
                ],
            },
            {
                "name": "credential.unlock",
                "kind": VAULT_CREDENTIAL_KIND_UNLOCK,
                "purpose": VAULT_CREDENTIAL_PURPOSE_UNLOCK,
                "steps": [
                    step("CREDENTIAL_BEGIN", VAULT_CREDENTIAL_ACTION_POLICY_READ, 1, VAULT_CREDENTIAL_OUTCOME_NONE, VAULT_CREDENTIAL_WORK_POLICY_READ, &["CREDENTIAL_CHANGED"]),
                    step("CREDENTIAL_WORK_DONE", VAULT_CREDENTIAL_ACTION_ROOT_READ, 2, VAULT_CREDENTIAL_OUTCOME_NONE, VAULT_CREDENTIAL_WORK_ROOT_READ, &["CREDENTIAL_CHANGED"]),
                    step("CREDENTIAL_WORK_DONE", VAULT_CREDENTIAL_ACTION_PROMPT, 3, VAULT_CREDENTIAL_OUTCOME_NONE, VAULT_CREDENTIAL_WORK_NONE, &["CREDENTIAL_CHANGED"]),
                    step("CREDENTIAL_CANCEL", 0, 4, VAULT_CREDENTIAL_OUTCOME_CANCELLED, VAULT_CREDENTIAL_WORK_NONE, &["CREDENTIAL_CHANGED"]),
                ],
            },
        ],
    })
}

#[test]
fn flow_steps_fixture_matches_generator_and_covers_every_handler() {
    let value = flow_steps_fixture();
    // Every effect bit, credential action bit and work kind has a registered
    // handler in this first fixture; later flows append only their own cases.
    let actions = value["actions"].as_array().unwrap();
    let mut seen_bits = 0u32;
    for action in actions {
        let bit = action["bit"].as_u64().unwrap() as u32;
        let value_bits = action["value"].as_u64().unwrap() as u32;
        assert_eq!(value_bits, 1 << bit);
        assert_eq!(seen_bits & value_bits, 0);
        seen_bits |= value_bits;
    }
    assert_eq!(seen_bits, 0x7ff);
    let work = value["work"].as_array().unwrap();
    let mut work_values: Vec<u32> = work
        .iter()
        .map(|entry| entry["value"].as_u64().unwrap() as u32)
        .collect();
    work_values.sort_unstable();
    assert_eq!(work_values, (0..=5).collect::<Vec<_>>());
    let events = value["events"].as_array().unwrap();
    let numbers: Vec<u64> = events
        .iter()
        .map(|entry| entry["number"].as_u64().unwrap())
        .collect();
    assert_eq!(numbers, (68..=74).collect::<Vec<_>>());
    let bytes = format!("{}\n", serde_json::to_string_pretty(&value).unwrap()).into_bytes();
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/app/flow_steps_v1.json");
    crate::adapter_contracts::check_file(&path, &bytes);
}

#[test]
fn cancel_unknown_is_clean_only_before_commit_was_sent() {
    use super::{CancelOutcome, clean_before_commit, outcome_for_cancel};
    assert!(clean_before_commit(CancelOutcome::Unknown, false));
    assert!(!clean_before_commit(CancelOutcome::Unknown, true));
    assert_eq!(
        outcome_for_cancel(CancelOutcome::Unknown, VAULT_CREDENTIAL_REASON_USER, false),
        VAULT_CREDENTIAL_OUTCOME_CANCELLED
    );
    assert_eq!(
        outcome_for_cancel(CancelOutcome::Unknown, VAULT_CREDENTIAL_REASON_USER, true),
        VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN
    );
    assert_eq!(
        outcome_for_cancel(
            CancelOutcome::Uncertain,
            VAULT_CREDENTIAL_REASON_USER,
            false
        ),
        VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN
    );
    assert_eq!(
        outcome_for_cancel(CancelOutcome::Changed, VAULT_CREDENTIAL_REASON_USER, true),
        VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED
    );
}

#[test]
fn credential_results_report_the_other_owner_wake() {
    let _guard = crate::lock_process_owner_for_test();
    super::super::set_auto_lock_delay_seconds(30);
    let ticket = crate::vault_work_begin(crate::viewing_api::private_work::VAULT_WORK_CREDENTIAL);
    assert_ne!(ticket, 0);
    let facts = crate::viewing_api::admission::VAULT_FACT_FOREGROUND;
    let began = unsafe {
        vault_credential_begin(
            ticket,
            VAULT_CREDENTIAL_KIND_UNLOCK,
            VAULT_CREDENTIAL_PURPOSE_UNLOCK,
            0,
            VAULT_CREDENTIAL_METHOD_PIN,
            std::ptr::null(),
            0,
            std::ptr::null(),
            0,
            1_000,
            facts,
            0,
            [1u8; 24].as_ptr(),
            24,
        )
    };
    assert_eq!(began.status, VaultNativeStatus::Ok);
    let safe = facts | crate::viewing_api::admission::VAULT_FACT_DEVICE_SAFE;
    let background = crate::vault_lifecycle_event(
        crate::viewing_api::lifecycle::LIFECYCLE_BACKGROUND,
        1_000,
        safe,
        0,
    );
    assert_eq!(background.status, VaultNativeStatus::Ok);
    let cancelled = crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, 1_000);
    assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    assert!(
        cancelled.wake_ms > 0 && cancelled.wake_ms <= 30_000,
        "credential result carries the background grace wake: {}",
        cancelled.wake_ms
    );
    let _ = crate::vault_work_end(ticket);
}

#[test]
fn begin_keeps_the_native_clock_boot_identity() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = crate::vault_work_begin(crate::viewing_api::private_work::VAULT_WORK_CREDENTIAL);
    assert_ne!(ticket, 0);
    let mut clock = [0u8; 24];
    clock[..16].copy_from_slice(b"unit-boot-000001");
    let facts = crate::viewing_api::admission::VAULT_FACT_FOREGROUND;
    let began = unsafe {
        vault_credential_begin(
            ticket,
            VAULT_CREDENTIAL_KIND_UNLOCK,
            VAULT_CREDENTIAL_PURPOSE_UNLOCK,
            0,
            VAULT_CREDENTIAL_METHOD_PIN,
            std::ptr::null(),
            0,
            std::ptr::null(),
            0,
            1_000,
            facts,
            0,
            clock.as_ptr(),
            clock.len(),
        )
    };
    assert_eq!(began.status, VaultNativeStatus::Ok);
    {
        let owner = crate::viewing_api::healthy_lock().unwrap();
        let flow = owner.operation.flow.as_ref().expect("flow");
        assert_eq!(&flow.clock_boot, &clock[..16]);
    }
    let _ = vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, 1_000);
    let _ = crate::vault_work_end(ticket);
}
