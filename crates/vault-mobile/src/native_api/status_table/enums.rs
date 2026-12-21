//! The closed code sets Swift and Kotlin switch over. Each case takes its number
//! from the Rust constant, so neither platform spells one.
use super::{camel, lower_first};
use crate::{
    export_api,
    viewing_api::{auto_lock::AUTO_LOCK_DELAYS_SECONDS, privacy},
    wallet_api,
};
use vault_protocol::{NetworkId, UrMessageType};
use vault_store::multi_wallet::{ActivityKind, CredentialMethod};

struct Enum {
    /// The type and its raw type.
    swift: Option<(&'static str, &'static str)>,
    /// The class, and its value's name and type.
    kotlin: Option<(&'static str, &'static str, &'static str)>,
    rows: Vec<(&'static str, u64)>,
}

fn enums() -> [Enum; 9] {
    [
        Enum {
            swift: Some(("VaultUrMessageType", "UInt32")),
            kotlin: Some(("VaultUrMessageType", "nativeValue", "Int")),
            rows: vec![
                ("UNKNOWN", UrMessageType::Unknown as u64),
                ("ACCOUNT", UrMessageType::Account as u64),
                ("ROUND_REQUEST", UrMessageType::RoundRequest as u64),
                ("ROUND_RESPONSE", UrMessageType::RoundResponse as u64),
                (
                    "UNSUPPORTED_PROTOCOL",
                    crate::UR_UNSUPPORTED_PROTOCOL.into(),
                ),
            ],
        },
        Enum {
            swift: Some(("IOSVaultNetwork", "UInt32")),
            kotlin: Some(("VaultNetwork", "wire", "Byte")),
            rows: vec![
                ("MAINNET", NetworkId::Mainnet as u64),
                ("TESTNET", NetworkId::Testnet as u64),
            ],
        },
        Enum {
            swift: Some(("IOSAccountExportKind", "UInt32")),
            kotlin: Some(("AndroidAccountExportKind", "nativeValue", "Int")),
            rows: vec![
                ("ACCOUNT", export_api::ACCOUNT_EXPORT_KIND.into()),
                (
                    "RECEIVE_ADDRESS",
                    export_api::RECEIVE_ADDRESS_EXPORT_KIND.into(),
                ),
            ],
        },
        Enum {
            swift: Some(("IOSWalletCredentialMethod", "UInt8")),
            kotlin: Some(("WalletCredentialMethod", "wire", "Byte")),
            rows: vec![
                ("PIN", CredentialMethod::Pin as u64),
                ("PASSWORD", CredentialMethod::Password as u64),
            ],
        },
        Enum {
            swift: Some(("IOSSecurityEventKind", "UInt8")),
            kotlin: Some(("SecurityEventKind", "tag", "Int")),
            rows: vec![
                ("CREATED", ActivityKind::Created as u64),
                ("RESTORED", ActivityKind::Restored as u64),
                ("SIGNED", ActivityKind::Signed as u64),
                ("NETWORK", ActivityKind::Network as u64),
                ("IGNORED", ActivityKind::Ignored as u64),
                ("SETTINGS", ActivityKind::Settings as u64),
                ("PHRASE_VIEWED", ActivityKind::PhraseViewed as u64),
                ("FAILED_UNLOCK", ActivityKind::FailedUnlock as u64),
            ],
        },
        Enum {
            swift: Some(("IOSWalletOutcome", "UInt32")),
            kotlin: None,
            rows: vec![
                ("OK", wallet_api::OK.into()),
                ("MISMATCH", wallet_api::MISMATCH.into()),
                ("DUPLICATE", wallet_api::DUPLICATE.into()),
                ("FULL", wallet_api::FULL.into()),
                ("DELAYED", wallet_api::DELAYED.into()),
                ("STORAGE", wallet_api::STORAGE.into()),
                ("STALE", wallet_api::STALE.into()),
                ("PENDING", wallet_api::PENDING.into()),
                ("INVALID", wallet_api::INVALID.into()),
            ],
        },
        Enum {
            swift: Some(("IOSWalletAttemptKind", "UInt8")),
            kotlin: None,
            rows: vec![
                ("UNLOCK", wallet_api::ENTRY_UNLOCK.into()),
                ("OLD_PASSCODE", wallet_api::ENTRY_OLD_PASSCODE.into()),
                ("NEW_PASSCODE", wallet_api::ENTRY_NEW_PASSCODE.into()),
                ("DELETE", wallet_api::ENTRY_DELETE.into()),
                ("ADD", wallet_api::ENTRY_ADD.into()),
            ],
        },
        Enum {
            swift: Some(("IOSSelectedReauthorizationPurpose", "UInt8")),
            kotlin: Some(("ReadPurpose", "wire", "Byte")),
            rows: vec![
                ("ORDINARY_SIGN", wallet_api::READ_ORDINARY_SIGN.into()),
                (
                    "SHARED_SPEND_FINISH",
                    wallet_api::READ_SHARED_SPEND_FINISH.into(),
                ),
                (
                    "SIGNING_ROUND_FINISH",
                    wallet_api::READ_SIGNING_ROUND_FINISH.into(),
                ),
                ("PHRASE", wallet_api::READ_PHRASE.into()),
                ("PQ_ACCOUNT_QR", wallet_api::READ_PQ_ACCOUNT_QR.into()),
            ],
        },
        Enum {
            swift: None,
            kotlin: Some(("PrivacyInventory", "code", "Int")),
            rows: vec![
                ("DEFERRED", privacy::INVENTORY_DEFERRED.into()),
                ("EMPTY", privacy::INVENTORY_EMPTY.into()),
                ("OCCUPIED", privacy::INVENTORY_OCCUPIED.into()),
                ("UNAVAILABLE", privacy::INVENTORY_UNAVAILABLE.into()),
            ],
        },
    ]
}

fn joined<T: ToString>(values: &[T]) -> String {
    let values: Vec<_> = values.iter().map(T::to_string).collect();
    values.join(", ")
}

pub(super) fn kotlin() -> String {
    let mut out = format!(
        "\ninternal val AUTO_LOCK_DELAYS = setOf({})\n",
        joined(&AUTO_LOCK_DELAYS_SECONDS)
    );
    for set in enums() {
        let Some((class, property, kind)) = set.kotlin else {
            continue;
        };
        out.push_str(&format!(
            "\ninternal enum class {class}(val {property}: {kind}) {{\n"
        ));
        for (name, value) in set.rows {
            out.push_str(&format!("    {name}({value}),\n"));
        }
        out.push_str("    ;\n    companion object\n}\n");
    }
    out
}

pub(super) fn swift() -> String {
    let mut out = format!(
        "\nlet autoLockDelays = [{}]\n",
        joined(&AUTO_LOCK_DELAYS_SECONDS)
    );
    for set in enums() {
        let Some((name, raw)) = set.swift else {
            continue;
        };
        out.push_str(&format!("\nenum {name}: {raw}, CaseIterable {{\n"));
        for (case, value) in set.rows {
            let case = lower_first(&camel(&case.to_ascii_lowercase()));
            out.push_str(&format!("  case {case} = {value}\n"));
        }
        out.push_str("}\n");
    }
    out
}

// Names are the Dart channel contract. Channel-only cases have no numeric ABI.
pub(super) fn credential_contract(root: &std::path::Path) {
    use crate::viewing_api::operation::*;
    type Cases = &'static [(&'static str, Option<u32>)];
    let groups: &[(&str, Cases)] = &[
        (
            "CredentialMethod",
            &[
                ("pin", Some(VAULT_CREDENTIAL_METHOD_PIN)),
                ("password", Some(VAULT_CREDENTIAL_METHOD_PASSWORD)),
            ],
        ),
        (
            "CredentialPurpose",
            &[
                ("unlock", Some(VAULT_CREDENTIAL_PURPOSE_UNLOCK)),
                ("current", Some(VAULT_CREDENTIAL_PURPOSE_CURRENT)),
                ("set", Some(VAULT_CREDENTIAL_PURPOSE_SET)),
                ("confirm", Some(VAULT_CREDENTIAL_PURPOSE_CONFIRM)),
                ("delete", Some(VAULT_CREDENTIAL_PURPOSE_DELETE)),
                ("authorize", Some(VAULT_CREDENTIAL_PURPOSE_AUTHORIZE)),
            ],
        ),
        (
            "CredentialFlow",
            &[
                ("unlock", None),
                ("setupCreate", None),
                ("setupRestore", None),
                ("change", None),
                ("signing", None),
                ("phrase", None),
                ("account", None),
                ("removal", None),
                ("biometricRemoval", None),
                ("signingPolicy", None),
                ("networkSwitch", None),
            ],
        ),
        (
            "CredentialAction",
            &[
                ("back", None),
                ("cancel", None),
                ("switchToPin", None),
                ("switchToPassword", None),
            ],
        ),
        (
            "CredentialFeedback",
            &[
                ("none", Some(VAULT_CREDENTIAL_FEEDBACK_NONE)),
                ("mismatch", Some(VAULT_CREDENTIAL_FEEDBACK_MISMATCH)),
                (
                    "confirmationMismatch",
                    Some(VAULT_CREDENTIAL_FEEDBACK_CONFIRMATION_MISMATCH),
                ),
                ("duplicate", Some(VAULT_CREDENTIAL_FEEDBACK_DUPLICATE)),
                (
                    "biometricCancelled",
                    Some(VAULT_CREDENTIAL_FEEDBACK_BIOMETRIC_CANCELLED),
                ),
                (
                    "faceIDUnavailable",
                    Some(VAULT_CREDENTIAL_FEEDBACK_FACE_ID_UNAVAILABLE),
                ),
                (
                    "touchIDUnavailable",
                    Some(VAULT_CREDENTIAL_FEEDBACK_TOUCH_ID_UNAVAILABLE),
                ),
                (
                    "biometricsUnavailable",
                    Some(VAULT_CREDENTIAL_FEEDBACK_BIOMETRICS_UNAVAILABLE),
                ),
                (
                    "biometricsLockedOut",
                    Some(VAULT_CREDENTIAL_FEEDBACK_BIOMETRICS_LOCKED_OUT),
                ),
                ("delayed", Some(VAULT_CREDENTIAL_FEEDBACK_DELAYED)),
            ],
        ),
        (
            "CredentialSigningKind",
            &[("amount", None), ("vote", None), ("request", None)],
        ),
        (
            "CredentialOutcome",
            &[
                ("completed", Some(VAULT_CREDENTIAL_OUTCOME_COMPLETED)),
                ("cancelled", Some(VAULT_CREDENTIAL_OUTCOME_CANCELLED)),
                ("absent", Some(VAULT_CREDENTIAL_OUTCOME_ABSENT)),
            ],
        ),
        (
            "CredentialFailureCode",
            &[
                (
                    "invalidRequest",
                    Some(VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST),
                ),
                (
                    "staleOperation",
                    Some(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION),
                ),
                ("denied", Some(VAULT_CREDENTIAL_OUTCOME_DENIED)),
                ("unavailable", Some(VAULT_CREDENTIAL_OUTCOME_UNAVAILABLE)),
                (
                    "cleanupUncertain",
                    Some(VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN),
                ),
                ("busy", Some(VAULT_CREDENTIAL_OUTCOME_BUSY)),
                ("inactive", Some(VAULT_CREDENTIAL_OUTCOME_INACTIVE)),
                ("expired", Some(VAULT_CREDENTIAL_OUTCOME_EXPIRED)),
                (
                    "custodyMissing",
                    Some(VAULT_CREDENTIAL_OUTCOME_CUSTODY_MISSING),
                ),
                (
                    "custodyCorrupt",
                    Some(VAULT_CREDENTIAL_OUTCOME_CUSTODY_CORRUPT),
                ),
                ("transport", None),
                ("invalidPayload", None),
                ("payloadConsumed", None),
                ("disposed", None),
            ],
        ),
        (
            "CredentialRevocationReason",
            &[
                ("user", Some(VAULT_CREDENTIAL_REASON_USER)),
                ("background", Some(VAULT_CREDENTIAL_REASON_BACKGROUND)),
                ("capture", Some(VAULT_CREDENTIAL_REASON_CAPTURE)),
                ("screenshot", None),
                ("lock", Some(VAULT_CREDENTIAL_REASON_LOCK)),
                ("expired", Some(VAULT_CREDENTIAL_REASON_EXPIRED)),
                (
                    "selectionReplaced",
                    Some(VAULT_CREDENTIAL_REASON_SELECTION_REPLACED),
                ),
                ("detached", Some(VAULT_CREDENTIAL_REASON_DETACHED)),
            ],
        ),
        (
            "PrivacyState",
            &[
                ("open", None),
                ("locked", None),
                ("empty", None),
                ("lockUnconfirmed", None),
                ("unavailable", None),
            ],
        ),
    ];
    let mut out = String::from("// Generated by native_api/status_table/enums.rs. Do not edit.\n");
    for (name, cases) in groups {
        // Keep the generated source stable under the pinned Dart formatter.
        if cases.iter().all(|(_, number)| number.is_none()) {
            let names = cases.iter().map(|(case, _)| *case).collect::<Vec<_>>();
            let line = format!("enum {name} {{ {} }}", names.join(", "));
            if line.len() <= 80 {
                out.push_str(&format!("\n{line}\n"));
                continue;
            }
        }
        out.push_str(&format!("\nenum {name} {{\n"));
        for (index, (case, number)) in cases.iter().enumerate() {
            if let Some(n) = number {
                if index > 0 {
                    out.push('\n');
                }
                out.push_str(&format!("  /// Native value {n}.\n"));
            }
            out.push_str(&format!("  {case},\n"));
        }
        out.push_str("}\n");
    }
    crate::adapter_contracts::check_file(
        &root.join("app/lib/core/native/generated/credential_contract_enums.dart"),
        out.as_bytes(),
    );
}
