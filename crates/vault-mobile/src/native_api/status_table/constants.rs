//! The numbers Rust owns and native relays. One table writes the C definitions
//! Swift reads and the Kotlin objects, so neither platform spells a number.
use super::enums;
use crate::round_api::flow::*;
use crate::storage::wallet_files::{
    OBSERVE_COUNTER, OBSERVE_DOCUMENT, OBSERVE_JOURNAL_FINISHED, OBSERVE_JOURNAL_PENDING,
    OBSERVE_ROOT_RECORD, OBSERVE_UNCERTAIN, OrphanState,
    ROOT_RECORD_BYTES as WALLET_ROOT_RECORD_BYTES, RootFact,
};
use crate::storage::{
    VAULT_POLICY_OP_BOOTSTRAP, VAULT_POLICY_OP_READ, VAULT_POLICY_OP_READ_CACHED,
    VAULT_POLICY_OP_SET, VAULT_POLICY_SETTING_AUTO_LOCK,
    VAULT_POLICY_SETTING_ONE_TIME_ADDRESS_VERIFICATION, VAULT_STORAGE_AREA_POLICY,
    VAULT_STORAGE_AREA_SECURITY_LOG, VAULT_STORAGE_AREA_VAULT,
};
use crate::viewing_api::{
    address_flow::*, admission::*, camera_permission::*, lifecycle::*, operation::*,
    presentation::*, privacy, private_work::*, session::*, setup_flow::*, word_borrow::*,
};
use crate::wallet_api::{
    COMMITTED_CHANGED, UNCERTAIN, UNCHANGED, UNKNOWN_HANDLE, VAULT_WALLET_COMMAND_COMMIT,
    VAULT_WALLET_COMMAND_OBSERVE, VAULT_WALLET_COMMAND_READ_ROOT_RECORD,
    VAULT_WALLET_COMMAND_ROOT_RECORD,
};
use vault_store::multi_wallet::{
    ACTIVITY_MAX_DAY, COUNTER_BYTES, DOCUMENT_BYTES, PASSWORD_MAX_BYTES, PASSWORD_MIN_BYTES,
    PIN_DIGITS, WALLET_NAME_MAX_BYTES, security_log_sealed_bytes,
};
use vault_store::native_vault::{BackupQuizOutcome, PAYLOAD_BYTES};

pub(super) const KOTLIN: &str =
    "app/android/app/src/main/kotlin/com/keplr/vizor/vault/VaultNativeConstants.kt";
pub(super) const BEGIN: &str = "/* BEGIN generated constants */";
pub(super) const END: &str = "/* END generated constants */";

struct Group {
    kotlin: &'static str,
    /// Follows `VAULT_` in every C name.
    c: &'static str,
    rows: Vec<(&'static str, u64)>,
}

/// Names come from the Rust constants themselves, without their shared prefix.
macro_rules! group {
    ($kotlin:literal, $c:literal, $($value:ident)+) => {
        Group {
            kotlin: $kotlin,
            c: $c,
            rows: vec![$({
                let name = stringify!($value);
                let name = name.strip_prefix("VAULT_").unwrap_or(name);
                (name.strip_prefix($c).unwrap_or(name), u64::from($value))
            }),+],
        }
    };
}

fn groups() -> Vec<Group> {
    let privacy = {
        use privacy::*;
        let mut group = group!("PrivacyCommand", "PRIVACY_",
            BIND PROTECT OBSERVE SETTLE WORD_SETTLED RETRY READY REMOVED DETACH SNAPSHOT
            OS_SAFE SURFACES_SAFE WORD_BORROW NATIVE_FAULT FORCE SELECTION_RETIRED
            DID_REMOVE ATTACH);
        group.rows.extend([
            ("FLAG_HELD", HELD.into()),
            ("FLAG_RELEASABLE", RELEASABLE.into()),
            ("FLAG_PUBLISH", PUBLISH.into()),
            ("FLAG_INSTALL", INSTALL.into()),
            ("FLAG_ATTACHED", ATTACHED.into()),
            ("FLAG_EXHAUSTED", EXHAUSTED.into()),
            ("REPLY_SNAPSHOT", Reply::Snapshot as u64),
            ("REPLY_REMOVE", Reply::Remove as u64),
            ("REPLY_RELEASED", Reply::Released as u64),
            ("REPLY_UNSAFE", Reply::Unsafe as u64),
            ("REPLY_STALE", Reply::Stale as u64),
            ("STATE_OPEN", State::Open as u64),
            ("STATE_LOCKED", State::Locked as u64),
            ("STATE_EMPTY", State::Empty as u64),
            ("STATE_LOCK_UNCONFIRMED", State::LockUnconfirmed as u64),
            ("STATE_UNAVAILABLE", State::Unavailable as u64),
        ]);
        group
    };
    vec![
        group!("SessionCommand", "SESSION_",
            SESSION_STATE SESSION_ADMISSION_BEGIN SESSION_ADMISSION_END SESSION_CLEANUP_FAILED
            SESSION_LOCK_PENDING SESSION_LOCK_IN_FLIGHT SESSION_LOCK_FAILURE
            SESSION_CLOSE_PENDING SESSION_SWITCH_PENDING SESSION_CLEANUP_FAULT),
        group!("SnapshotFlag", "SNAPSHOT_", SNAPSHOT_LOCK_FAILED SNAPSHOT_ADDITION),
        group!("LifecycleEvent", "LIFECYCLE_",
            LIFECYCLE_ACTIVE LIFECYCLE_INACTIVE LIFECYCLE_BACKGROUND LIFECYCLE_LOCK_NOW
            LIFECYCLE_WAKE LIFECYCLE_ADMISSION LIFECYCLE_DRAIN LIFECYCLE_USER_LOCK
            LIFECYCLE_CLOSE_HIDDEN LIFECYCLE_SETTLE LIFECYCLE_DETACHED
            LIFECYCLE_ROUND_CANCEL LIFECYCLE_ROUND_END LIFECYCLE_ROUND_HIDE
            LIFECYCLE_ROUND_SETTLED LIFECYCLE_SCAN_START
            LIFECYCLE_CAMERA_CLOSED LIFECYCLE_ADDRESS_VERIFY LIFECYCLE_SCAN_CANCEL
            LIFECYCLE_FLOW_END LIFECYCLE_WORK_FAILED LIFECYCLE_WORK_DONE LIFECYCLE_HIDDEN
            LIFECYCLE_EFFECTS_DONE LIFECYCLE_PERMISSION_REQUEST LIFECYCLE_PERMISSION_ARMED
            LIFECYCLE_PERMISSION_GRANTED LIFECYCLE_PERMISSION_DENIED
            LIFECYCLE_PERMISSION_FAILED LIFECYCLE_USER_LEAVE
            LIFECYCLE_CREDENTIAL_BEGIN LIFECYCLE_CREDENTIAL_SUBMIT
            LIFECYCLE_CREDENTIAL_PROMPT_DONE LIFECYCLE_CREDENTIAL_WORK_DONE
            LIFECYCLE_CREDENTIAL_CANCEL LIFECYCLE_CREDENTIAL_REVOKE
            LIFECYCLE_CREDENTIAL_BIOMETRIC_DONE
            LIFECYCLE_SETUP_EFFECTS_DONE LIFECYCLE_SETUP_FLOW_END
            LIFECYCLE_SETUP_SUSPEND LIFECYCLE_SETUP_RESUME
            LIFECYCLE_SETUP_WORK_FAILED),
        group!("LifecycleEffect", "LIFECYCLE_EFFECT_",
            LIFECYCLE_EFFECT_COVER LIFECYCLE_EFFECT_RETIRE LIFECYCLE_EFFECT_END_OWNERS
            LIFECYCLE_EFFECT_STOP LIFECYCLE_EFFECT_RELEASE_CAMERA LIFECYCLE_EFFECT_IDLE_RESET
            LIFECYCLE_EFFECT_PUBLISH LIFECYCLE_EFFECT_HOLD LIFECYCLE_EFFECT_RELEASE
            LIFECYCLE_EFFECT_RESUME LIFECYCLE_EFFECT_REFRESH_COVER LIFECYCLE_EFFECT_KEEP_FRAME
            LIFECYCLE_EFFECT_LOCK_FAILED LIFECYCLE_EFFECT_EXPIRE_APPROVAL
            LIFECYCLE_EFFECT_CANCEL_APPROVAL LIFECYCLE_EFFECT_CLEANUP_DELAYED
            LIFECYCLE_EFFECT_CAMERA_REGISTER
            LIFECYCLE_EFFECT_CAMERA_CLOSE LIFECYCLE_EFFECT_ADDRESS_VERIFY
            LIFECYCLE_EFFECT_FLOW_COVER LIFECYCLE_EFFECT_FLOW_RETIRE LIFECYCLE_EFFECT_FLOW_CHANGED
            LIFECYCLE_EFFECT_PERMISSION_CHANGED LIFECYCLE_EFFECT_CREDENTIAL_CHANGED
            LIFECYCLE_EFFECT_SETUP_CHANGED),
        group!("CredentialKind", "CREDENTIAL_KIND_",
            VAULT_CREDENTIAL_KIND_UNLOCK VAULT_CREDENTIAL_KIND_DELETE
            VAULT_CREDENTIAL_KIND_SETUP VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL
            VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL VAULT_CREDENTIAL_KIND_PHRASE_VIEW),
        group!("CredentialPurpose", "CREDENTIAL_PURPOSE_",
            VAULT_CREDENTIAL_PURPOSE_UNLOCK VAULT_CREDENTIAL_PURPOSE_CURRENT
            VAULT_CREDENTIAL_PURPOSE_SET VAULT_CREDENTIAL_PURPOSE_CONFIRM
            VAULT_CREDENTIAL_PURPOSE_DELETE VAULT_CREDENTIAL_PURPOSE_AUTHORIZE),
        group!("CredentialMethod", "CREDENTIAL_METHOD_",
            VAULT_CREDENTIAL_METHOD_PIN VAULT_CREDENTIAL_METHOD_PASSWORD),
        group!("CredentialFeedback", "CREDENTIAL_FEEDBACK_",
            VAULT_CREDENTIAL_FEEDBACK_NONE VAULT_CREDENTIAL_FEEDBACK_MISMATCH
            VAULT_CREDENTIAL_FEEDBACK_CONFIRMATION_MISMATCH
            VAULT_CREDENTIAL_FEEDBACK_DUPLICATE
            VAULT_CREDENTIAL_FEEDBACK_BIOMETRIC_CANCELLED
            VAULT_CREDENTIAL_FEEDBACK_FACE_ID_UNAVAILABLE
            VAULT_CREDENTIAL_FEEDBACK_TOUCH_ID_UNAVAILABLE
            VAULT_CREDENTIAL_FEEDBACK_BIOMETRICS_UNAVAILABLE
            VAULT_CREDENTIAL_FEEDBACK_BIOMETRICS_LOCKED_OUT
            VAULT_CREDENTIAL_FEEDBACK_DELAYED),
        group!("CredentialAction", "CREDENTIAL_ACTION_",
            VAULT_CREDENTIAL_ACTION_PROMPT VAULT_CREDENTIAL_ACTION_ROOT_READ
            VAULT_CREDENTIAL_ACTION_POLICY_READ VAULT_CREDENTIAL_ACTION_COUNTER_WRITE
            VAULT_CREDENTIAL_ACTION_PROBE VAULT_CREDENTIAL_ACTION_SETTLEMENT_CHECKPOINT
            VAULT_CREDENTIAL_ACTION_BIOMETRIC VAULT_CREDENTIAL_ACTION_RETIRE_BIOMETRIC
            VAULT_CREDENTIAL_ACTION_COMMIT VAULT_CREDENTIAL_ACTION_ACK
            VAULT_CREDENTIAL_ACTION_CANCEL),
        group!("CredentialWork", "CREDENTIAL_WORK_",
            VAULT_CREDENTIAL_WORK_NONE VAULT_CREDENTIAL_WORK_ROOT_READ
            VAULT_CREDENTIAL_WORK_POLICY_READ VAULT_CREDENTIAL_WORK_COUNTER_WRITE
            VAULT_CREDENTIAL_WORK_SETTLEMENT_CHECKPOINT
            VAULT_CREDENTIAL_WORK_BIOMETRIC_RETIRE),
        group!("CredentialWorkResult", "CREDENTIAL_WORK_RESULT_",
            VAULT_CREDENTIAL_WORK_RESULT_OK VAULT_CREDENTIAL_WORK_RESULT_FAILED
            VAULT_CREDENTIAL_WORK_RESULT_UNREADABLE
            VAULT_CREDENTIAL_WORK_RESULT_UNCERTAIN VAULT_CREDENTIAL_WORK_RESULT_LOST
            VAULT_CREDENTIAL_WORK_RESULT_MISMATCH),
        group!("CredentialBiometric", "CREDENTIAL_BIOMETRIC_",
            VAULT_CREDENTIAL_BIOMETRIC_SUCCESS VAULT_CREDENTIAL_BIOMETRIC_CANCELLED
            VAULT_CREDENTIAL_BIOMETRIC_UNAVAILABLE VAULT_CREDENTIAL_BIOMETRIC_LOCKED_OUT
            VAULT_CREDENTIAL_BIOMETRIC_INVALIDATED VAULT_CREDENTIAL_BIOMETRIC_STORAGE
            VAULT_CREDENTIAL_BIOMETRIC_NOT_CONFIGURED),
        group!("CredentialBiometricPurpose", "CREDENTIAL_BIOMETRIC_PURPOSE_",
            VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_NONE
            VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_SIGNING
            VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_ACCOUNT
            VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_PHRASE
            VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_UNLOCK
            VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_DELETE),
        group!("CredentialSigningPolicy", "CREDENTIAL_SIGNING_POLICY_",
            VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL
            VAULT_CREDENTIAL_SIGNING_POLICY_THEN_BIOMETRICS),
        group!("CredentialOutcome", "CREDENTIAL_OUTCOME_",
            VAULT_CREDENTIAL_OUTCOME_NONE VAULT_CREDENTIAL_OUTCOME_COMPLETED
            VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED
            VAULT_CREDENTIAL_OUTCOME_COMPLETED_RETIRED
            VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED_RETIRED
            VAULT_CREDENTIAL_OUTCOME_CANCELLED VAULT_CREDENTIAL_OUTCOME_ABSENT
            VAULT_CREDENTIAL_OUTCOME_STORAGE VAULT_CREDENTIAL_OUTCOME_STALE
            VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION VAULT_CREDENTIAL_OUTCOME_BUSY
            VAULT_CREDENTIAL_OUTCOME_INACTIVE VAULT_CREDENTIAL_OUTCOME_EXPIRED
            VAULT_CREDENTIAL_OUTCOME_DENIED VAULT_CREDENTIAL_OUTCOME_UNAVAILABLE
            VAULT_CREDENTIAL_OUTCOME_UNAVAILABLE_RETIRED
            VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN
            VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST
            VAULT_CREDENTIAL_OUTCOME_CUSTODY_MISSING
            VAULT_CREDENTIAL_OUTCOME_CUSTODY_CORRUPT
            VAULT_CREDENTIAL_OUTCOME_INVALID_LEASE VAULT_CREDENTIAL_OUTCOME_CONSUMED),
        group!("CredentialReason", "CREDENTIAL_REASON_",
            VAULT_CREDENTIAL_REASON_USER VAULT_CREDENTIAL_REASON_BACKGROUND
            VAULT_CREDENTIAL_REASON_LOCK VAULT_CREDENTIAL_REASON_EXPIRED
            VAULT_CREDENTIAL_REASON_SELECTION_REPLACED
            VAULT_CREDENTIAL_REASON_DETACHED VAULT_CREDENTIAL_REASON_CAPTURE),
        group!("CredentialPromptDone", "CREDENTIAL_PROMPT_DONE_",
            VAULT_CREDENTIAL_PROMPT_DONE_BACK VAULT_CREDENTIAL_PROMPT_DONE_CANCEL),
        group!("SetupMode", "SETUP_MODE_",
            VAULT_SETUP_MODE_CREATE VAULT_SETUP_MODE_RESTORE),
        group!("SetupPhase", "SETUP_PHASE_",
            VAULT_SETUP_PHASE_CHOICE VAULT_SETUP_PHASE_CREDENTIAL
            VAULT_SETUP_PHASE_INTRODUCTION VAULT_SETUP_PHASE_WORDS_READY
            VAULT_SETUP_PHASE_QUIZ_READY VAULT_SETUP_PHASE_EXHAUSTED
            VAULT_SETUP_PHASE_CONFIRMED VAULT_SETUP_PHASE_SAVING
            VAULT_SETUP_PHASE_RESTORE_INPUT VAULT_SETUP_PHASE_COMPLETED
            VAULT_SETUP_PHASE_CANCELLED
            VAULT_SETUP_PHASE_CANCELLED_AFTER_BACKUP_EXHAUSTION
            VAULT_SETUP_PHASE_FAILED),
        group!("SetupOutcome", "SETUP_OUTCOME_",
            VAULT_SETUP_OUTCOME_NONE VAULT_SETUP_OUTCOME_COMPLETED
            VAULT_SETUP_OUTCOME_CANCELLED VAULT_SETUP_OUTCOME_BACKUP_EXHAUSTED
            VAULT_SETUP_OUTCOME_STORAGE VAULT_SETUP_OUTCOME_EXPIRED
            VAULT_SETUP_OUTCOME_INACTIVE VAULT_SETUP_OUTCOME_UNAVAILABLE
            VAULT_SETUP_OUTCOME_BUSY VAULT_SETUP_OUTCOME_STALE
            VAULT_SETUP_OUTCOME_INVALID_REQUEST VAULT_SETUP_OUTCOME_REWOUND
            VAULT_SETUP_OUTCOME_DENIED VAULT_SETUP_OUTCOME_INTERRUPTED
            VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN VAULT_SETUP_OUTCOME_INVALID_WORDS
            VAULT_SETUP_OUTCOME_ABSENT VAULT_SETUP_OUTCOME_CLOSED),
        group!("SetupRefusal", "SETUP_REFUSAL_",
            VAULT_SETUP_REFUSAL_NONE VAULT_SETUP_REFUSAL_STORAGE
            VAULT_SETUP_REFUSAL_EXPIRED VAULT_SETUP_REFUSAL_INACTIVE
            VAULT_SETUP_REFUSAL_UNAVAILABLE VAULT_SETUP_REFUSAL_DENIED),
        group!("SetupAction", "SETUP_ACTION_",
            VAULT_SETUP_ACTION_PROMPT VAULT_SETUP_ACTION_WORK
            VAULT_SETUP_ACTION_SECRET_ERASE VAULT_SETUP_ACTION_RETIRE),
        group!("SetupCommand", "SETUP_COMMAND_",
            VAULT_SETUP_COMMAND_CHOOSE_METHOD VAULT_SETUP_COMMAND_REVEAL_WORDS
            VAULT_SETUP_COMMAND_SHOW_WORDS_AGAIN VAULT_SETUP_COMMAND_BEGIN_QUIZ
            VAULT_SETUP_COMMAND_SAVE VAULT_SETUP_COMMAND_RESUME_DISPLAY
            VAULT_SETUP_COMMAND_ADVANCE_WORDS VAULT_SETUP_COMMAND_CHOOSE_QUIZ
            VAULT_SETUP_COMMAND_BACK VAULT_SETUP_COMMAND_CANCEL
            VAULT_SETUP_COMMAND_INPUT_CANCEL),
        group!("SetupWork", "SETUP_WORK_",
            VAULT_SETUP_WORK_NONE VAULT_SETUP_WORK_DRAFT_WORDS
            VAULT_SETUP_WORK_QUIZ_CHOICES VAULT_SETUP_WORK_SAVE_PREPARE
            VAULT_SETUP_WORK_SAVE_STAGE VAULT_SETUP_WORK_BIOMETRIC_BIND
            VAULT_SETUP_WORK_SAVE_COMMIT VAULT_SETUP_WORK_SAVE_ACK),
        group!("SetupWorkResult", "SETUP_WORK_RESULT_",
            VAULT_SETUP_WORK_RESULT_OK VAULT_SETUP_WORK_RESULT_FAILED
            VAULT_SETUP_WORK_RESULT_STORAGE VAULT_SETUP_WORK_RESULT_UNCERTAIN
            VAULT_SETUP_WORK_RESULT_LOST VAULT_SETUP_WORK_RESULT_MISMATCH
            VAULT_SETUP_WORK_RESULT_SKIPPED VAULT_SETUP_WORK_RESULT_PENDING),
        group!("SetupFlag", "SETUP_FLAG_",
            VAULT_SETUP_FLAG_SUSPENDED VAULT_SETUP_FLAG_QUIZ_PROTECTED
            VAULT_SETUP_FLAG_WORDS_RELEASED VAULT_SETUP_FLAG_INPUT_ACTIVE
            VAULT_SETUP_FLAG_BIOMETRICS VAULT_SETUP_FLAG_CREDENTIAL_ACCEPTED
            VAULT_SETUP_FLAG_CREDENTIAL_REWOUND VAULT_SETUP_FLAG_BORROW_OPEN
            VAULT_SETUP_FLAG_SAVE_COMMITTED VAULT_SETUP_FLAG_RETIRED),
        group!("SetupFeedback", "SETUP_FEEDBACK_",
            VAULT_SETUP_FEEDBACK_NONE VAULT_SETUP_FEEDBACK_INVALID_WORDS
            VAULT_SETUP_FEEDBACK_BIOMETRIC_SKIPPED),
        group!("SetupMethod", "SETUP_METHOD_",
            VAULT_SETUP_METHOD_PIN VAULT_SETUP_METHOD_PASSWORD),
        group!("SetupCause", "SETUP_CAUSE_",
            SETUP_CAUSE_NONE SETUP_CAUSE_CANCELLED SETUP_CAUSE_INTERRUPTED
            SETUP_CAUSE_UNAVAILABLE SETUP_CAUSE_EXPIRED SETUP_CAUSE_CAPTURE
            SETUP_CAUSE_EXPOSURE),
        group!("SetupBorrowKind", "SETUP_BORROW_KIND_",
            SETUP_BORROW_KIND_WORDS SETUP_BORROW_KIND_QUIZ),
        group!("FlowPhase", "FLOW_",
            FLOW_SCANNING FLOW_STOPPING FLOW_CANDIDATE FLOW_PRESENTING FLOW_CLOSING
            FLOW_DRAINED FLOW_CLOSED),
        group!("LifecycleReply", "LIFECYCLE_REPLY_",
            LIFECYCLE_REPLY_LOCKED LIFECYCLE_REPLY_BUSY LIFECYCLE_REPLY_STORAGE
            LIFECYCLE_REPLY_INTERRUPTED LIFECYCLE_REPLY_CLOSED LIFECYCLE_REPLY_NOT_OPEN
            LIFECYCLE_REPLY_SETTLED LIFECYCLE_REPLY_ROUND_CLOSED
            LIFECYCLE_REPLY_ROUND_RETAINED LIFECYCLE_REPLY_ROUND_ABSENT
            LIFECYCLE_REPLY_ROUND_HIDDEN LIFECYCLE_REPLY_ROUND_REVIEW
            LIFECYCLE_REPLY_ROUND_RESPONSE LIFECYCLE_REPLY_PERMISSION_GRANTED
            LIFECYCLE_REPLY_PERMISSION_DENIED LIFECYCLE_REPLY_PERMISSION_UNAVAILABLE),
        group!("RoundPhase", "ROUND_PHASE_",
            ROUND_PHASE_NONE ROUND_PHASE_SCANNING ROUND_PHASE_STOPPING ROUND_PHASE_STOPPED
            ROUND_PHASE_PREPARING ROUND_PHASE_REVIEW ROUND_PHASE_APPROVAL ROUND_PHASE_RESPONSE
            ROUND_PHASE_CLOSING),
        group!("LifecycleFlag", "LIFECYCLE_FLAG_",
            LIFECYCLE_FLAG_ADMITTED LIFECYCLE_FLAG_DRAIN LIFECYCLE_FLAG_USER_LEAVE_CONSUMED),
        group!("CameraOsStatus", "CAMERA_OS_",
            VAULT_CAMERA_OS_NOT_DETERMINED VAULT_CAMERA_OS_DENIED
            VAULT_CAMERA_OS_RESTRICTED VAULT_CAMERA_OS_AUTHORIZED),
        group!("PermissionPhase", "PERMISSION_PHASE_",
            VAULT_PERMISSION_PHASE_NONE VAULT_PERMISSION_PHASE_ARM
            VAULT_PERMISSION_PHASE_PROMPT VAULT_PERMISSION_PHASE_COMPLETE
            VAULT_PERMISSION_PHASE_REVOKED),
        privacy,
        group!("AdmitPurpose", "ADMIT_",
            VAULT_ADMIT_START VAULT_ADMIT_READ VAULT_ADMIT_CLOSE VAULT_ADMIT_RESUME
            VAULT_ADMIT_CAMERA VAULT_ADMIT_OWNED),
        group!("AdmissionFact", "FACT_",
            VAULT_FACT_FOREGROUND VAULT_FACT_CLEANUP_FAULT VAULT_FACT_ROOT
            VAULT_FACT_OPERATION VAULT_FACT_CAMERA_OWNER VAULT_FACT_PRESENTATION
            VAULT_FACT_ROOT_REGISTERED VAULT_FACT_EXCLUSIVE VAULT_FACT_UNREGISTERED
            VAULT_FACT_UNCOVERED VAULT_FACT_DEVICE_SAFE VAULT_FACT_STALE
            VAULT_FACT_CAMERA_RETAINED),
        group!("AdmissionCode", "ADMISSION_",
            VAULT_ADMISSION_OK VAULT_ADMISSION_STORAGE VAULT_ADMISSION_INACTIVE
            VAULT_ADMISSION_BUSY),
        group!("StorageArea", "STORAGE_AREA_",
            VAULT_STORAGE_AREA_VAULT VAULT_STORAGE_AREA_SECURITY_LOG VAULT_STORAGE_AREA_POLICY),
        group!("PolicySetting", "POLICY_SETTING_",
            VAULT_POLICY_SETTING_ONE_TIME_ADDRESS_VERIFICATION VAULT_POLICY_SETTING_AUTO_LOCK),
        group!("PolicyOp", "POLICY_OP_",
            VAULT_POLICY_OP_BOOTSTRAP VAULT_POLICY_OP_READ VAULT_POLICY_OP_SET
            VAULT_POLICY_OP_READ_CACHED),
        group!("QrDisplay", "QR_",
            VAULT_QR_ACCOUNT VAULT_QR_RESPONSE VAULT_QR_BOOST VAULT_QR_HELD
            VAULT_QR_SHOW VAULT_QR_BRIGHT),
        group!("RetainFact", "RETAIN_", VAULT_RETAIN_CLOSING VAULT_RETAIN_ROOT_LOST),
        group!("PrivateWorkCode", "WORK_",
            VAULT_WORK_ADDRESS_SCAN VAULT_WORK_SECRET_REVEAL VAULT_WORK_SIGNING_ROUND
            VAULT_WORK_UNIFIED_SCAN VAULT_WORK_CREDENTIAL VAULT_WORK_SETUP
            VAULT_WORK_PHASE_PRIVATE VAULT_WORK_PHASE_RETAINED VAULT_WORK_PHASE_SIGNING_DISPLAY
            VAULT_WORK_RETIRE_INACTIVE VAULT_WORK_RETIRE_BACKGROUND VAULT_WORK_RETIRE_LOCK),
        Group {
            kotlin: "QuizOutcome",
            c: "QUIZ_",
            rows: vec![
                ("RETRY", BackupQuizOutcome::Retry as u64),
                ("EXHAUSTED", BackupQuizOutcome::Exhausted as u64),
                ("COMPLETE", BackupQuizOutcome::Complete as u64),
            ],
        },
        Group {
            kotlin: "VaultLimits",
            c: "LIMIT_",
            rows: vec![
                (
                    "PROTECTED_ACTION_MS",
                    crate::SESSION_TIMEOUT.as_millis() as u64,
                ),
                (
                    "SETUP_DRAFT_MS",
                    crate::vault_api::DRAFT_TIMEOUT.as_millis() as u64,
                ),
                ("WALLET_DOCUMENT_BYTES", DOCUMENT_BYTES as u64),
                ("WALLET_COUNTER_BYTES", COUNTER_BYTES as u64),
                ("WALLET_ROOT_RECORD_BYTES", WALLET_ROOT_RECORD_BYTES as u64),
                ("VAULT_PAYLOAD_BYTES", PAYLOAD_BYTES as u64),
                ("SECURITY_LOG_BYTES", security_log_sealed_bytes() as u64),
                ("SECURITY_LOG_MAX_DAY", u64::from(ACTIVITY_MAX_DAY)),
                ("SECURITY_LOG_MAX_COUNT", u64::from(u8::MAX)),
                ("VAULT_NAME_BYTES", WALLET_NAME_MAX_BYTES as u64),
                ("AVATARS", crate::wallet_api::VAULT_AVATAR_COUNT as u64),
                ("PIN_DIGITS", PIN_DIGITS as u64),
                ("PASSWORD_MIN_BYTES", PASSWORD_MIN_BYTES as u64),
                ("PASSWORD_MAX_BYTES", PASSWORD_MAX_BYTES as u64),
                (
                    "PASSPHRASE_BYTES",
                    vault_store::passphrase::MAX_RAW_PASSPHRASE_BYTES as u64,
                ),
                (
                    "UR_FRAGMENT_BYTES",
                    vault_protocol::MAX_UR_FRAGMENT_BYTES as u64,
                ),
            ],
        },
        Group {
            kotlin: "WalletCommand",
            c: "WALLET_COMMAND_",
            rows: vec![
                ("COMMIT", VAULT_WALLET_COMMAND_COMMIT as u64),
                ("OBSERVE", VAULT_WALLET_COMMAND_OBSERVE as u64),
                ("ROOT_RECORD", VAULT_WALLET_COMMAND_ROOT_RECORD as u64),
                (
                    "READ_ROOT_RECORD",
                    VAULT_WALLET_COMMAND_READ_ROOT_RECORD as u64,
                ),
            ],
        },
        Group {
            kotlin: "WalletOrphanCode",
            c: "WALLET_ORPHAN_",
            rows: vec![
                ("ABSENT", OrphanState::Absent.code() as u64),
                ("PREPARE_ONLY", OrphanState::PrepareOnly.code() as u64),
                ("ROOT_ONLY", OrphanState::RootOnly.code() as u64),
                ("DOCUMENT_ONLY", OrphanState::DocumentOnly.code() as u64),
                ("BOTH", OrphanState::Both.code() as u64),
                ("CUSTODY_MISSING", OrphanState::CustodyMissing.code() as u64),
                (
                    "INTERRUPTED_SETUP",
                    OrphanState::InterruptedSetup.code() as u64,
                ),
                ("CORRUPT", OrphanState::Corrupt.code() as u64),
                ("UNAVAILABLE", OrphanState::Unavailable.code() as u64),
                ("UNCERTAIN", OrphanState::Uncertain.code() as u64),
            ],
        },
        Group {
            kotlin: "WalletObserveFlag",
            c: "WALLET_OBSERVE_",
            rows: vec![
                ("ROOT_RECORD", OBSERVE_ROOT_RECORD as u64),
                ("DOCUMENT", OBSERVE_DOCUMENT as u64),
                ("COUNTER", OBSERVE_COUNTER as u64),
                ("JOURNAL_PENDING", OBSERVE_JOURNAL_PENDING as u64),
                ("JOURNAL_FINISHED", OBSERVE_JOURNAL_FINISHED as u64),
                ("UNCERTAIN", OBSERVE_UNCERTAIN as u64),
            ],
        },
        Group {
            kotlin: "WalletSettlementResult",
            c: "WALLET_SETTLEMENT_",
            rows: vec![
                ("UNCHANGED", UNCHANGED as u64),
                ("COMMITTED_CHANGED", COMMITTED_CHANGED as u64),
                ("UNCERTAIN", UNCERTAIN as u64),
                ("UNKNOWN_HANDLE", UNKNOWN_HANDLE as u64),
            ],
        },
        Group {
            kotlin: "WalletRootFact",
            c: "WALLET_ROOT_FACT_",
            rows: vec![
                ("ABSENT", RootFact::Absent.code() as u64),
                ("KEYCHAIN", RootFact::Keychain.code() as u64),
                ("WRAPPED_KEY", RootFact::WrappedKey.code() as u64),
            ],
        },
    ]
}

pub(super) fn kotlin(header: &str) -> String {
    let mut out = format!("{header}\npackage com.keplr.vizor.vault\n");
    for group in groups() {
        out.push_str(&format!("\ninternal object {} {{\n", group.kotlin));
        for (name, value) in group.rows {
            // Kotlin clocks are Long.
            let long = if name.ends_with("_MS") { "L" } else { "" };
            out.push_str(&format!("    const val {name} = {value}{long}\n"));
        }
        out.push_str("}\n");
    }
    out + &enums::kotlin()
}

pub(super) fn c() -> String {
    let mut out = format!("{BEGIN}\n");
    for group in groups() {
        for (name, value) in group.rows {
            out.push_str(&format!("#define VAULT_{}{name} {value}u\n", group.c));
        }
    }
    out + END
}

#[cfg(test)]
mod tests {
    #[test]
    fn lifecycle_effect_bits_are_distinct_powers_of_two() {
        let effects = super::groups()
            .into_iter()
            .find(|group| group.kotlin == "LifecycleEffect")
            .expect("lifecycle effect group");
        let mut seen = 0_u64;
        for (name, value) in effects.rows {
            assert!(value.is_power_of_two(), "{name} is not one bit");
            assert_eq!(seen & value, 0, "{name} overlaps an earlier effect");
            seen |= value;
        }
    }
}
