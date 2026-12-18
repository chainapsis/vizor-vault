//! The closed code sets Swift and Kotlin switch over. Each case takes its number
//! from the Rust constant, so neither platform spells one.
use super::{camel, lower_first};
use crate::{
    export_api,
    vault_files::MARKER_HEAD,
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
                ("SIGN_REQUEST", crate::UR_SIGN_REQUEST.into()),
                ("SIGN_RESPONSE", crate::UR_SIGN_RESPONSE.into()),
                ("ROUND_REQUEST", UrMessageType::RoundRequest as u64),
                ("ROUND_RESPONSE", UrMessageType::RoundResponse as u64),
                ("BATCH_REQUEST", crate::UR_BATCH_REQUEST.into()),
                ("BATCH_RESPONSE", crate::UR_BATCH_RESPONSE.into()),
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
        "\ninternal val VAULT_MARKER_HEAD = byteArrayOf({})\ninternal val AUTO_LOCK_DELAYS = setOf({})\n",
        joined(&MARKER_HEAD),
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
        "\nlet vaultMarkerHead = Data([{}])\nlet autoLockDelays = [{}]\n",
        joined(&MARKER_HEAD),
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
