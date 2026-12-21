use super::super::lifecycle::{LIFECYCLE_ACTIVE, LIFECYCLE_BACKGROUND, LIFECYCLE_LOCK_NOW};
use super::super::private_work::*;
use super::super::session::test_commands::{
    SESSION_CLOSE_REQUEST, SESSION_LOCK_CLAIM, SESSION_LOCK_STEP,
};
use super::*;
use crate::native_api::VaultNativeStatus;

const FIXTURE: &str = "../../fixtures/app/admission_v1.json";
const PURPOSES: [(&str, u32); 6] = [
    ("start", VAULT_ADMIT_START),
    ("read", VAULT_ADMIT_READ),
    ("close", VAULT_ADMIT_CLOSE),
    ("resume", VAULT_ADMIT_RESUME),
    ("camera", VAULT_ADMIT_CAMERA),
    ("owned", VAULT_ADMIT_OWNED),
];
const FACTS: [(&str, u32); 6] = [
    ("foreground", VAULT_FACT_FOREGROUND),
    ("cleanupFault", VAULT_FACT_CLEANUP_FAULT),
    ("root", VAULT_FACT_ROOT),
    ("operation", VAULT_FACT_OPERATION),
    ("presentation", VAULT_FACT_PRESENTATION),
    ("stale", VAULT_FACT_STALE),
];
const DECISIONS: [(&str, u32); 4] = [
    ("ok", VAULT_ADMISSION_OK),
    ("storage", VAULT_ADMISSION_STORAGE),
    ("inactive", VAULT_ADMISSION_INACTIVE),
    ("busy", VAULT_ADMISSION_BUSY),
];
const KINDS: [(&str, u32); 6] = [
    ("addressScan", VAULT_WORK_ADDRESS_SCAN),
    ("secretReveal", VAULT_WORK_SECRET_REVEAL),
    ("signingRound", VAULT_WORK_SIGNING_ROUND),
    ("unifiedScan", VAULT_WORK_UNIFIED_SCAN),
    ("credential", VAULT_WORK_CREDENTIAL),
    ("setup", VAULT_WORK_SETUP),
];

fn name(table: &[(&'static str, u32)], value: u32) -> &'static str {
    table.iter().find(|row| row.1 == value).unwrap().0
}

/// Every purpose against each single fact and each registered kind, plus the
/// order between two refusals. Native tests read the same rows.
fn fixture() -> String {
    let table = |rows: &[(&str, u32)]| {
        let rows: Vec<_> = rows.iter().map(|(k, v)| format!("\"{k}\": {v}")).collect();
        format!("{{{}}}", rows.join(", "))
    };
    let mut cases = Vec::new();
    let mut case = |purpose: u32, facts: u32, kind: Option<u32>| {
        let ticket = kind.map(|kind| vault_work_begin(kind));
        assert_ne!(ticket, Some(0));
        let decision = vault_admission(purpose, facts);
        if let Some(ticket) = ticket {
            assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
        }
        let work = kind.map_or("null".into(), |kind| format!("\"{}\"", name(&KINDS, kind)));
        cases.push(format!(
            "    {{\"purpose\": \"{}\", \"facts\": {facts}, \"work\": {work}, \"decision\": \"{}\"}}",
            name(&PURPOSES, purpose),
            name(&DECISIONS, decision)
        ));
    };
    for (_, purpose) in PURPOSES {
        case(purpose, 0, None);
        case(purpose, VAULT_FACT_FOREGROUND, None);
        for (_, fact) in &FACTS[1..] {
            case(purpose, VAULT_FACT_FOREGROUND | fact, None);
        }
        for (_, kind) in KINDS {
            case(purpose, VAULT_FACT_FOREGROUND, Some(kind));
        }
        case(purpose, VAULT_FACT_CLEANUP_FAULT | VAULT_FACT_ROOT, None);
        case(purpose, VAULT_FACT_ROOT | VAULT_FACT_OPERATION, None);
        // An interrupted read stays interrupted, but a cleanup fault still wins.
        let stale = VAULT_FACT_FOREGROUND | VAULT_FACT_STALE;
        case(purpose, stale | VAULT_FACT_OPERATION, None);
        case(purpose, stale | VAULT_FACT_CLEANUP_FAULT, None);
    }
    format!(
        "{{\n  \"version\": 1,\n  \"purposes\": {},\n  \"facts\": {},\n  \"decisions\": {},\n  \"workKinds\": {},\n  \"cases\": [\n{}\n  ]\n}}\n",
        table(&PURPOSES),
        table(&FACTS),
        table(&DECISIONS),
        table(&KINDS),
        cases.join(",\n")
    )
}

fn foreground() {
    crate::viewing_api::lifecycle::tests::auto_lock_event(LIFECYCLE_ACTIVE, 0, 1, 0);
}

#[test]
fn admission_fixture_matches_rust() {
    let _guard = crate::lock_process_owner_for_test();
    foreground();
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(FIXTURE);
    let expected = fixture();
    if std::env::var_os("VAULT_WRITE_ADAPTER_CONTRACTS").is_some() {
        std::fs::write(&path, &expected).unwrap();
    }
    assert_eq!(std::fs::read_to_string(path).unwrap(), expected);
}

/// The whole rule, written out: which registered kind refuses which purpose.
#[test]
fn a_live_round_or_scan_refuses_every_user_wallet_change() {
    let _guard = crate::lock_process_owner_for_test();
    foreground();
    for (kind, refused) in [
        (
            VAULT_WORK_ADDRESS_SCAN,
            [true, true, true, true, false, false],
        ),
        (
            VAULT_WORK_SECRET_REVEAL,
            [true, true, true, true, true, false],
        ),
        (
            VAULT_WORK_SIGNING_ROUND,
            [true, true, true, false, false, false],
        ),
        (
            VAULT_WORK_UNIFIED_SCAN,
            [true, true, true, false, false, false],
        ),
        (VAULT_WORK_CREDENTIAL, [false; 6]),
        (VAULT_WORK_SETUP, [true, true, true, true, true, false]),
    ] {
        let ticket = vault_work_begin(kind);
        assert_ne!(ticket, 0);
        assert_ne!(vault_activity_flags() & SNAPSHOT_PRIVATE_PRESENTATION, 0);
        assert_eq!(
            crate::vault_session_snapshot(0).flags & SNAPSHOT_PRIVATE_PRESENTATION,
            SNAPSHOT_PRIVATE_PRESENTATION
        );
        for ((purpose, code), refused) in PURPOSES.into_iter().zip(refused) {
            let expected = if refused {
                VAULT_ADMISSION_BUSY
            } else {
                VAULT_ADMISSION_OK
            };
            assert_eq!(
                vault_admission(code, VAULT_FACT_FOREGROUND),
                expected,
                "{purpose} during {}",
                name(&KINDS, kind)
            );
        }
        assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
    }
}

/// Native registers the credential operation, then its start handler asks. That
/// order must admit; the root it reserves next refuses everyone else.
#[test]
fn a_credential_operation_admits_its_own_start_and_its_root_refuses_the_next() {
    let _guard = crate::lock_process_owner_for_test();
    foreground();
    let operation = vault_work_begin(VAULT_WORK_CREDENTIAL);
    let holding = VAULT_FACT_FOREGROUND | VAULT_FACT_ROOT;
    for purpose in [VAULT_ADMIT_START, VAULT_ADMIT_CLOSE] {
        assert_eq!(
            vault_admission(purpose, VAULT_FACT_FOREGROUND),
            VAULT_ADMISSION_OK
        );
        assert_eq!(vault_admission(purpose, holding), VAULT_ADMISSION_BUSY);
    }
    assert_eq!(vault_work_end(operation), VaultNativeStatus::Ok);
}

#[test]
fn session_state_refuses_every_purpose_in_one_order() {
    let _guard = crate::lock_process_owner_for_test();
    foreground();
    let each = |facts, expected| {
        for (purpose, code) in PURPOSES {
            assert_eq!(vault_admission(code, facts), expected, "{purpose}");
        }
    };
    each(VAULT_FACT_FOREGROUND, VAULT_ADMISSION_OK);

    // Background closes admission even when a native foreground fact is stale.
    crate::viewing_api::lifecycle::tests::auto_lock_event(LIFECYCLE_BACKGROUND, 1, 1, 30);
    each(VAULT_FACT_FOREGROUND, VAULT_ADMISSION_INACTIVE);
    foreground();
    each(VAULT_FACT_FOREGROUND, VAULT_ADMISSION_OK);

    // A user Lock pends as busy. An Auto-lock fence also closes the foreground.
    let claim =
        crate::viewing_api::session::test_commands::session_command(SESSION_LOCK_CLAIM, 2, 0);
    assert_eq!(claim.status, VaultNativeStatus::Ok);
    each(VAULT_FACT_FOREGROUND, VAULT_ADMISSION_BUSY);
    each(0, VAULT_ADMISSION_INACTIVE);
    while crate::viewing_api::session::test_commands::session_command(
        SESSION_LOCK_STEP,
        3,
        claim.ticket,
    )
    .status
        == VaultNativeStatus::Pending
    {}
    each(VAULT_FACT_FOREGROUND, VAULT_ADMISSION_OK);
    let request =
        crate::viewing_api::lifecycle::tests::auto_lock_event(LIFECYCLE_LOCK_NOW, 4, 1, 0);
    assert_eq!(request.lock, 1);
    each(VAULT_FACT_FOREGROUND, VAULT_ADMISSION_INACTIVE);

    // A cleanup fault wins over both, whichever side saw it.
    each(
        VAULT_FACT_CLEANUP_FAULT | VAULT_FACT_ROOT,
        VAULT_ADMISSION_STORAGE,
    );
    vault_work_fault(VAULT_WORK_CREDENTIAL);
    each(0, VAULT_ADMISSION_STORAGE);
}

#[test]
fn a_background_close_request_does_not_ask_for_admission() {
    let _guard = crate::lock_process_owner_for_test();
    foreground();
    let round = vault_work_begin(VAULT_WORK_SIGNING_ROUND);
    assert_eq!(
        vault_admission(VAULT_ADMIT_CLOSE, VAULT_FACT_FOREGROUND),
        VAULT_ADMISSION_BUSY
    );
    // Retirement must still close the hidden context beneath that round.
    assert_eq!(
        crate::viewing_api::session::test_commands::session_command(SESSION_CLOSE_REQUEST, 0, 0)
            .status,
        VaultNativeStatus::Ok
    );
    assert_eq!(vault_work_end(round), VaultNativeStatus::Ok);
}

#[test]
fn a_retained_display_needs_live_work_and_no_fact_against_it() {
    let _guard = crate::lock_process_owner_for_test();
    foreground();
    let round = vault_work_begin(VAULT_WORK_SIGNING_ROUND);
    assert_eq!(vault_work_retained(round, 0), 1);
    for facts in [VAULT_RETAIN_CLOSING, VAULT_RETAIN_ROOT_LOST, 3, 4, u32::MAX] {
        assert_eq!(vault_work_retained(round, facts), 0);
    }
    for unknown in [0, round + 1] {
        assert_eq!(vault_work_retained(unknown, 0), 0);
    }
    // Temporary inactivity keeps the display; a Lock request ends it.
    crate::viewing_api::lifecycle::tests::auto_lock_event(
        super::super::lifecycle::LIFECYCLE_INACTIVE,
        1,
        1,
        0,
    );
    assert_eq!(vault_work_retained(round, 0), 1);
    crate::viewing_api::lifecycle::tests::auto_lock_event(LIFECYCLE_LOCK_NOW, 2, 1, 0);
    assert_eq!(vault_work_retained(round, 0), 0);
    assert_eq!(vault_work_end(round), VaultNativeStatus::Ok);
}

#[test]
fn a_cleanup_fault_ends_a_retained_display() {
    let _guard = crate::lock_process_owner_for_test();
    foreground();
    let round = vault_work_begin(VAULT_WORK_SIGNING_ROUND);
    vault_work_fault(VAULT_WORK_CREDENTIAL);
    assert_eq!(vault_work_retirement(round), 0);
    assert_eq!(vault_work_retained(round, 0), 0);
    assert_eq!(vault_work_end(round), VaultNativeStatus::Ok);
}

#[test]
fn unknown_input_fails_closed() {
    let _guard = crate::lock_process_owner_for_test();
    foreground();
    for (purpose, facts) in [
        (0, VAULT_FACT_FOREGROUND),
        (7, VAULT_FACT_FOREGROUND),
        (VAULT_ADMIT_START, (KNOWN_FACTS + 1) | VAULT_FACT_FOREGROUND),
    ] {
        assert_eq!(vault_admission(purpose, facts), VAULT_ADMISSION_STORAGE);
    }
}

#[test]
fn only_a_current_id_shows_a_qr_and_only_a_response_brightens_it() {
    use {VAULT_QR_ACCOUNT as ACCOUNT, VAULT_QR_BOOST as BOOST, VAULT_QR_RESPONSE as RESPONSE};
    let bright = VAULT_QR_SHOW | VAULT_QR_BRIGHT;
    for (facts, answer) in [
        (0, 0),
        (ACCOUNT, VAULT_QR_SHOW),
        (RESPONSE, VAULT_QR_SHOW),
        (ACCOUNT | RESPONSE, VAULT_QR_SHOW),
        (BOOST, 0),
        (ACCOUNT | BOOST, VAULT_QR_SHOW),
        (RESPONSE | BOOST, bright),
        (ACCOUNT | RESPONSE | BOOST, VAULT_QR_SHOW),
    ] {
        assert_eq!(vault_qr_display(facts), answer, "{facts}");
        assert_eq!(vault_qr_display(facts | VAULT_QR_HELD), 0, "{facts} held");
        assert_eq!(vault_qr_display(facts | 16), 0, "{facts} unknown");
    }
}

#[test]
fn activity_flags_deny_on_fault_and_follow_the_selected_transition() {
    let _guard = crate::lock_process_owner_for_test();
    foreground();
    assert_eq!(vault_activity_flags(), 0);
    owner().lock().unwrap().selection.wallet_transition = true;
    let both = SNAPSHOT_PRIVATE_PRESENTATION | SNAPSHOT_RUST_OPERATION_ACTIVE;
    assert_eq!(vault_activity_flags(), both);
    assert_eq!(
        vault_admission(VAULT_ADMIT_START, VAULT_FACT_FOREGROUND),
        VAULT_ADMISSION_BUSY
    );
    owner().lock().unwrap().selection.wallet_transition = false;
    assert_eq!(vault_activity_flags(), 0);
    vault_work_fault(VAULT_WORK_CREDENTIAL);
    assert_eq!(vault_activity_flags(), both);
}
