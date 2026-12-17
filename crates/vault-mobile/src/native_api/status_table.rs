//! Generate the Kotlin, Swift and Dart native status tables from `VaultNativeStatus`.
//! Regenerate with VAULT_WRITE_ADAPTER_CONTRACTS=1 cargo test -p vault-mobile --lib native_status_table
//!
//! Each Rust status is an explicit row of every generated table, including the statuses a
//! call site folds into a broader failure. The matches below have no wildcard arm, so a new
//! status does not compile until every site classifies it.

use super::VaultNativeStatus::{self, *};
use std::{collections::BTreeSet, path::Path};

pub(super) const ALL: [VaultNativeStatus; 31] = [
    Ok,
    InvalidInput,
    InvalidHandle,
    BindingMismatch,
    Pending,
    Expired,
    InvalidLease,
    Unavailable,
    SigningFailed,
    Internal,
    ResponseLimit,
    NetworkMismatch,
    ResourceLimit,
    ViewingUnavailable,
    ViewingStale,
    PassphraseMismatch,
    UnsupportedSapling,
    ConsensusBranchExpiry,
    OneTimeAddressVerificationDisabled,
    UnsupportedRequest,
    UnsupportedVersion,
    BackupMismatch,
    BackupExhausted,
    RoundContinuationUnavailable,
    ExternalSaplingRecipient,
    OrchardInflow,
    SaplingNewFunds,
    MixedPurpose,
    ExpiryOutOfRange,
    PqTransparentNotOwned,
    MultipleExternalRecipients,
];

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Category {
    Success,
    Refusal,
    Lifecycle,
    Unavailable,
    Storage,
    Native,
    Credential,
}

impl Category {
    const ALL: [Self; 7] = [
        Self::Success,
        Self::Refusal,
        Self::Lifecycle,
        Self::Unavailable,
        Self::Storage,
        Self::Native,
        Self::Credential,
    ];

    fn key(self) -> &'static str {
        match self {
            Self::Success => "success",
            Self::Refusal => "refusal",
            Self::Lifecycle => "lifecycle",
            Self::Unavailable => "unavailable",
            Self::Storage => "storage",
            Self::Native => "native",
            Self::Credential => "credential",
        }
    }
}

/// A status's category and its own platform failure, before any call site folds it.
/// A request refusal's failure is its `refusal_name`, the one spelling every layer uses.
fn canonical(status: VaultNativeStatus) -> (Category, Option<&'static str>) {
    if let Some(cause) = status.refusal_name() {
        return (Category::Refusal, Some(cause));
    }
    match status {
        Ok => (Category::Success, None),
        InvalidHandle | InvalidLease => (Category::Lifecycle, Some("cancelled")),
        Pending => (Category::Lifecycle, Some("busy")),
        Expired => (Category::Lifecycle, Some("expired")),
        Unavailable | ViewingUnavailable | ViewingStale => {
            (Category::Unavailable, Some("unavailable"))
        }
        Internal => (Category::Storage, Some("storage")),
        ResponseLimit => (Category::Native, None),
        PassphraseMismatch | BackupMismatch | BackupExhausted => (Category::Credential, None),
        InvalidInput
        | BindingMismatch
        | SigningFailed
        | NetworkMismatch
        | ResourceLimit
        | UnsupportedSapling
        | ConsensusBranchExpiry
        | OneTimeAddressVerificationDisabled
        | UnsupportedRequest
        | UnsupportedVersion
        | RoundContinuationUnavailable
        | ExternalSaplingRecipient
        | OrchardInflow
        | SaplingNewFunds
        | MixedPurpose
        | MultipleExternalRecipients
        | ExpiryOutOfRange
        | PqTransparentNotOwned => unreachable!("refusal_name names every request refusal"),
    }
}

/// The general-purpose platform channel prefixes failure codes with `vault_`. Both
/// platforms publish the disabled one-time verification refusal unprefixed.
fn channel_code(status: VaultNativeStatus) -> Option<String> {
    let failure = canonical(status).1?;
    Some(if status == OneTimeAddressVerificationDisabled {
        failure.to_owned()
    } else {
        format!("vault_{failure}")
    })
}

/// What a call site reports for one status.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Action {
    /// The status's own canonical failure.
    Own,
    /// The site's generic native failure.
    Native,
    /// The site rejects the status as impossible (Kotlin `null`).
    Reject,
}

struct Site {
    kotlin: &'static str,
    doc: &'static str,
    action: fn(VaultNativeStatus) -> Action,
    /// Numbers that are not Rust statuses.
    unknown: Action,
}

fn unified_scan(status: VaultNativeStatus) -> Action {
    match status {
        InvalidInput
        | InvalidHandle
        | BindingMismatch
        | Pending
        | Expired
        | InvalidLease
        | Unavailable
        | SigningFailed
        | Internal
        | NetworkMismatch
        | ResourceLimit
        | ViewingUnavailable
        | ViewingStale
        | UnsupportedSapling
        | ConsensusBranchExpiry
        | OneTimeAddressVerificationDisabled
        | UnsupportedRequest
        | UnsupportedVersion
        | RoundContinuationUnavailable
        | ExternalSaplingRecipient
        | OrchardInflow
        | SaplingNewFunds
        | MixedPurpose
        | MultipleExternalRecipients
        | ExpiryOutOfRange => Action::Own,
        // Status 33 is a signing refusal outside the unified scan failure vocabulary.
        Ok
        | ResponseLimit
        | PassphraseMismatch
        | BackupMismatch
        | BackupExhausted
        | PqTransparentNotOwned => Action::Native,
    }
}

fn begin_rejection(status: VaultNativeStatus) -> Action {
    match status {
        InvalidInput
        | BindingMismatch
        | Pending
        | Expired
        | Unavailable
        | SigningFailed
        | NetworkMismatch
        | ResourceLimit
        | ViewingUnavailable
        | ViewingStale
        | UnsupportedSapling
        | ConsensusBranchExpiry
        | OneTimeAddressVerificationDisabled
        | UnsupportedRequest
        | UnsupportedVersion
        | RoundContinuationUnavailable
        | ExternalSaplingRecipient
        | OrchardInflow
        | SaplingNewFunds
        | MixedPurpose
        | MultipleExternalRecipients
        | ExpiryOutOfRange => Action::Own,
        InvalidHandle => Action::Native,
        Ok
        | InvalidLease
        | Internal
        | ResponseLimit
        | PassphraseMismatch
        | BackupMismatch
        | BackupExhausted
        | PqTransparentNotOwned => Action::Reject,
    }
}

fn product_packet(status: VaultNativeStatus) -> Action {
    match status {
        InvalidInput
        | BindingMismatch
        | Pending
        | Expired
        | Unavailable
        | SigningFailed
        | Internal
        | NetworkMismatch
        | ResourceLimit
        | ViewingUnavailable
        | ViewingStale
        | UnsupportedSapling
        | ConsensusBranchExpiry
        | OneTimeAddressVerificationDisabled
        | UnsupportedRequest
        | UnsupportedVersion
        | RoundContinuationUnavailable
        | ExternalSaplingRecipient
        | OrchardInflow
        | SaplingNewFunds
        | MultipleExternalRecipients
        | ExpiryOutOfRange => Action::Own,
        Ok
        | InvalidHandle
        | InvalidLease
        | ResponseLimit
        | PassphraseMismatch
        | BackupMismatch
        | BackupExhausted
        | MixedPurpose
        | PqTransparentNotOwned => Action::Native,
    }
}

fn account_display(status: VaultNativeStatus) -> Action {
    match status {
        InvalidInput
        | BindingMismatch
        | Expired
        | SigningFailed
        | Internal
        | NetworkMismatch
        | ResourceLimit
        | UnsupportedSapling
        | ConsensusBranchExpiry
        | OneTimeAddressVerificationDisabled
        | UnsupportedRequest
        | UnsupportedVersion
        | ExternalSaplingRecipient
        | OrchardInflow
        | SaplingNewFunds
        | MultipleExternalRecipients
        | ExpiryOutOfRange => Action::Own,
        Ok
        | InvalidHandle
        | Pending
        | InvalidLease
        | Unavailable
        | ResponseLimit
        | ViewingUnavailable
        | ViewingStale
        | PassphraseMismatch
        | BackupMismatch
        | BackupExhausted
        | RoundContinuationUnavailable
        | MixedPurpose
        | PqTransparentNotOwned => Action::Native,
    }
}

fn passphrase_submit(status: VaultNativeStatus) -> Action {
    match status {
        InvalidInput
        | BindingMismatch
        | Expired
        | Unavailable
        | SigningFailed
        | Internal
        | NetworkMismatch
        | ResourceLimit
        | ViewingUnavailable
        | ViewingStale
        | UnsupportedSapling
        | ConsensusBranchExpiry
        | OneTimeAddressVerificationDisabled
        | UnsupportedRequest
        | UnsupportedVersion
        | ExternalSaplingRecipient
        | OrchardInflow
        | SaplingNewFunds
        | MultipleExternalRecipients
        | ExpiryOutOfRange => Action::Own,
        Ok
        | InvalidHandle
        | Pending
        | InvalidLease
        | ResponseLimit
        | PassphraseMismatch
        | BackupMismatch
        | BackupExhausted
        | RoundContinuationUnavailable
        | MixedPurpose
        | PqTransparentNotOwned => Action::Native,
    }
}

fn passphrase_commit(status: VaultNativeStatus) -> Action {
    match status {
        InvalidInput
        | BindingMismatch
        | Pending
        | Expired
        | Unavailable
        | SigningFailed
        | Internal
        | NetworkMismatch
        | ResourceLimit
        | ViewingUnavailable
        | ViewingStale
        | UnsupportedSapling
        | ConsensusBranchExpiry
        | OneTimeAddressVerificationDisabled
        | UnsupportedRequest
        | UnsupportedVersion
        | ExternalSaplingRecipient
        | OrchardInflow
        | SaplingNewFunds
        | MultipleExternalRecipients
        | ExpiryOutOfRange => Action::Own,
        Ok
        | InvalidHandle
        | InvalidLease
        | ResponseLimit
        | PassphraseMismatch
        | BackupMismatch
        | BackupExhausted
        | RoundContinuationUnavailable
        | MixedPurpose
        | PqTransparentNotOwned => Action::Native,
    }
}

const KOTLIN_SITES: [Site; 6] = [
    Site {
        kotlin: "unifiedFailure",
        doc: "Unified scan and its signing handoff.",
        action: unified_scan,
        unknown: Action::Native,
    },
    Site {
        kotlin: "vaultBeginRejectionFailure",
        doc: "Rejected native begin packets; null is not a begin rejection.",
        action: begin_rejection,
        unknown: Action::Reject,
    },
    Site {
        kotlin: "vaultProductPacketFailure",
        doc: "Native product packets with a nonzero status.",
        action: product_packet,
        unknown: Action::Native,
    },
    Site {
        kotlin: "vaultAccountDisplayFailure",
        doc: "Account display packets with a nonzero status.",
        action: account_display,
        unknown: Action::Native,
    },
    Site {
        kotlin: "vaultPassphraseSubmitFailure",
        doc: "Passphrase submission statuses that are not a submit result.",
        action: passphrase_submit,
        unknown: Action::Native,
    },
    Site {
        kotlin: "vaultPassphraseCommitFailure",
        doc: "Passphrase commit.",
        action: passphrase_commit,
        unknown: Action::Native,
    },
];

/// Which spellings the credential admission boundary decodes for a refusal.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Admission {
    Excluded,
    Prefixed,
    PrefixedAndBare,
}

fn credential_admission(status: VaultNativeStatus) -> Admission {
    match status {
        InvalidInput
        | BindingMismatch
        | SigningFailed
        | NetworkMismatch
        | ResourceLimit
        | UnsupportedSapling
        | ConsensusBranchExpiry
        | RoundContinuationUnavailable
        | ExternalSaplingRecipient
        | OrchardInflow
        | SaplingNewFunds
        | MultipleExternalRecipients
        | ExpiryOutOfRange => Admission::Prefixed,
        OneTimeAddressVerificationDisabled | UnsupportedRequest | UnsupportedVersion => {
            Admission::PrefixedAndBare
        }
        MixedPurpose | PqTransparentNotOwned => Admission::Excluded,
        Ok | InvalidHandle | Pending | Expired | InvalidLease | Unavailable | Internal
        | ResponseLimit | ViewingUnavailable | ViewingStale | PassphraseMismatch
        | BackupMismatch | BackupExhausted => Admission::Excluded,
    }
}

const KOTLIN: &str =
    "app/android/app/src/main/kotlin/com/keplr/vizor/vault/VaultNativeStatusTable.kt";
const SWIFT: &str = "app/ios/Runner/VaultNativeStatusTable.swift";
const DART: &str = "app/lib/core/native/generated/vault_native_status.dart";
const HEADER: &str = "// Generated by native_status_tables_match_rust from crates/vault-mobile/src/native_api.rs. Do not edit.";

fn name(status: VaultNativeStatus) -> String {
    format!("{status:?}")
}

fn upper_snake(snake: &str) -> String {
    snake.to_ascii_uppercase()
}

fn camel(snake: &str) -> String {
    let mut out = String::new();
    for (index, part) in snake.split('_').enumerate() {
        let mut chars = part.chars();
        if let Some(first) = chars.next() {
            if index == 0 {
                out.push(first);
            } else {
                out.push(first.to_ascii_uppercase());
            }
            out.extend(chars);
        }
    }
    out
}

fn lower_first(text: &str) -> String {
    let mut chars = text.chars();
    chars
        .next()
        .map(|first| first.to_ascii_lowercase().to_string() + chars.as_str())
        .unwrap_or_default()
}

fn quoted(value: Option<&str>) -> String {
    value.map_or("null".into(), |value| format!("\"{value}\""))
}

fn refusals(
    statuses: &[VaultNativeStatus],
) -> impl Iterator<Item = (VaultNativeStatus, &'static str)> + '_ {
    statuses
        .iter()
        .filter_map(|status| status.refusal_name().map(|cause| (*status, cause)))
}

fn kotlin_failure(status: VaultNativeStatus, action: Action) -> String {
    match action {
        Action::Own => format!(
            "VaultFailureCode.{}",
            upper_snake(canonical(status).1.expect("an owned failure"))
        ),
        Action::Native => "VaultFailureCode.NATIVE".into(),
        Action::Reject => "null".into(),
    }
}

fn kotlin_source(statuses: &[VaultNativeStatus]) -> String {
    let mut out = format!("{HEADER}\npackage com.keplr.vizor.vault\n\n");
    out.push_str("internal enum class VaultNativeStatusCategory {\n");
    for category in Category::ALL {
        out.push_str(&format!("    {},\n", upper_snake(category.key())));
    }
    out.push_str("}\n\n");
    out.push_str(
        "/** A Rust status, its general-purpose channel code and the refusal cause Dart copy uses. */\n\
         internal class VaultNativeStatusRow(\n    val status: Int,\n    val category: VaultNativeStatusCategory,\n    val channelCode: String?,\n    val refusalCause: String?,\n)\n\n",
    );
    out.push_str("internal val vaultNativeStatusRows = listOf(\n");
    for status in statuses {
        let (category, _) = canonical(*status);
        out.push_str(&format!(
            "    VaultNativeStatusRow({}, VaultNativeStatusCategory.{}, {}, {}), // {}\n",
            *status as u32,
            upper_snake(category.key()),
            quoted(channel_code(*status).as_deref()),
            quoted(status.refusal_name()),
            name(*status),
        ));
    }
    out.push_str(")\n\n");
    let numbers: Vec<_> = refusals(statuses)
        .map(|(status, _)| (status as u32).to_string())
        .collect();
    out.push_str(&format!(
        "/** This numeric group controls refusal rollback and the post-admission event. */\n\
         internal val vaultRequestRefusalStatuses = setOf({})\n\n",
        numbers.join(", ")
    ));
    out.push_str(
        "/** Local failures that carry a Rust request refusal select the same delivery path. */\n",
    );
    out.push_str("internal val vaultRequestRefusalFailures = setOf(\n");
    for (_, cause) in refusals(statuses) {
        out.push_str(&format!("    VaultFailureCode.{},\n", upper_snake(cause)));
    }
    out.push_str(")\n\n");
    out.push_str(
        "internal fun vaultRefusalChannelCode(code: VaultFailureCode): String? = when (code) {\n",
    );
    for (status, cause) in refusals(statuses) {
        out.push_str(&format!(
            "    VaultFailureCode.{} -> \"{}\"\n",
            upper_snake(cause),
            channel_code(status).expect("a refusal channel code")
        ));
    }
    out.push_str("    else -> null\n}\n");
    for site in KOTLIN_SITES {
        let returns = if site.unknown == Action::Reject
            || statuses
                .iter()
                .any(|status| (site.action)(*status) == Action::Reject)
        {
            "VaultFailureCode?"
        } else {
            "VaultFailureCode"
        };
        out.push_str(&format!(
            "\n/** {} */\ninternal fun {}(status: Int): {returns} = when (status) {{\n",
            site.doc, site.kotlin
        ));
        for status in statuses {
            out.push_str(&format!(
                "    {} -> {} // {}\n",
                *status as u32,
                kotlin_failure(*status, (site.action)(*status)),
                name(*status)
            ));
        }
        out.push_str(&format!(
            "    else -> {}\n}}\n",
            kotlin_failure(Ok, site.unknown)
        ));
    }
    out
}

fn swift_source(statuses: &[VaultNativeStatus]) -> String {
    let mut out = format!("{HEADER}\nenum VaultNativeStatusCategory {{\n");
    for category in Category::ALL {
        out.push_str(&format!("  case {}\n", category.key()));
    }
    out.push_str("}\n\n");
    out.push_str(
        "/// A Rust status, its general-purpose channel code and the refusal cause Dart copy uses.\n\
         struct VaultNativeStatusRow {\n  let status: UInt32\n  let category: VaultNativeStatusCategory\n  let channelCode: String?\n  let refusalCause: String?\n}\n\n",
    );
    out.push_str("enum VaultNativeStatusTable {\n  static let rows: [VaultNativeStatusRow] = [\n");
    for status in statuses {
        let swift_optional =
            |value: Option<&str>| value.map_or("nil".into(), |value| format!("\"{value}\""));
        out.push_str(&format!(
            "    VaultNativeStatusRow(status: {}, category: .{}, channelCode: {}, refusalCause: {}), // {}\n",
            *status as u32,
            canonical(*status).0.key(),
            swift_optional(channel_code(*status).as_deref()),
            swift_optional(status.refusal_name()),
            name(*status),
        ));
    }
    out.push_str("  ]\n}\n\nextension IOSVaultFailure {\n");
    out.push_str(
        "  /// Typed request refusals only; custody and cleanup status policies stay at their call sites.\n  static func requestRefusal(_ status: UInt32) -> Self? {\n    switch status {\n",
    );
    for status in statuses {
        let result = if canonical(*status).0 == Category::Refusal {
            ".rustStatus(status)"
        } else {
            "nil"
        };
        out.push_str(&format!(
            "    case {}: return {result} // {}\n",
            *status as u32,
            name(*status)
        ));
    }
    out.push_str("    default: return nil\n    }\n  }\n\n");
    out.push_str("  /// The Rust refusal cause of a local failure; Dart selects copy by this key.\n  var rustRefusalCause: String? {\n    switch self {\n");
    for (_, cause) in refusals(statuses) {
        out.push_str(&format!("    case .{}: return \"{cause}\"\n", camel(cause)));
    }
    out.push_str("    default: return nil\n    }\n  }\n\n");
    out.push_str("  /// The general-purpose channel spelling of a local Rust refusal.\n  var rustRefusalChannelCode: String? {\n    switch self {\n");
    for (status, cause) in refusals(statuses) {
        out.push_str(&format!(
            "    case .{}: return \"{}\"\n",
            camel(cause),
            channel_code(status).expect("a refusal channel code")
        ));
    }
    out.push_str("    default: return nil\n    }\n  }\n\n");
    out.push_str("  static let rustRefusalCauses: Set<String> = [\n");
    for (_, cause) in refusals(statuses) {
        out.push_str(&format!("    \"{cause}\",\n"));
    }
    out.push_str("  ]\n}\n");
    out
}

fn dart_source(statuses: &[VaultNativeStatus]) -> String {
    let mut out = format!(
        "{HEADER}\n// Source: crates/vault-mobile/src/native_api.rs; explicit u32 discriminants.\n\nenum VaultNativeStatusCategory {{\n"
    );
    for category in Category::ALL {
        out.push_str(&format!("  {},\n", category.key()));
    }
    out.push_str("}\n\nenum VaultNativeStatus {\n");
    for (index, status) in statuses.iter().enumerate() {
        let end = if index + 1 == statuses.len() {
            ';'
        } else {
            ','
        };
        let variant = lower_first(&name(*status));
        let value = *status as u32;
        let category = format!("VaultNativeStatusCategory.{}", canonical(*status).0.key());
        let refusal = status
            .refusal_name()
            .map_or("null".into(), |cause| format!("'{cause}'"));
        let line = format!("  {variant}({value}, {category}, {refusal}){end}");
        if line.len() <= 80 {
            out.push_str(&line);
        } else {
            out.push_str(&format!(
                "  {variant}(\n    {value},\n    {category},\n    {refusal},\n  ){end}"
            ));
        }
        out.push('\n');
    }
    out.push_str(
        "
  const VaultNativeStatus(this.wireValue, this.category, this.refusalName);

  final int wireValue;
  final VaultNativeStatusCategory category;

  /// The refusal cause key; copy selects its message by this name.
  final String? refusalName;

  static VaultNativeStatus fromWire(Object? value) {
    if (value is int && value >= 0 && value <= 0xffffffff) {
      for (final status in values) {
        if (status.wireValue == value) {
          return status;
        }
      }
    }
    throw const FormatException('Invalid native status');
  }
}

/// Refusal causes the unified scan reports by name.
const vaultUnifiedScanRefusalNames = <String>{
",
    );
    for (status, cause) in refusals(statuses) {
        if unified_scan(status) == Action::Own {
            out.push_str(&format!("  '{cause}',\n"));
        }
    }
    out.push_str(
        "};

/// Refusal codes the credential admission boundary decodes, as channels spell them.
const vaultCredentialAdmissionRefusalCodes = <String>{
",
    );
    for (status, cause) in refusals(statuses) {
        match credential_admission(status) {
            Admission::Excluded => {}
            Admission::Prefixed => out.push_str(&format!("  'vault_{cause}',\n")),
            Admission::PrefixedAndBare => {
                out.push_str(&format!("  'vault_{cause}',\n  '{cause}',\n"));
            }
        }
    }
    out.push_str("};\n");
    out
}

fn sources(statuses: &[VaultNativeStatus]) -> [(&'static str, String); 3] {
    [
        (KOTLIN, kotlin_source(statuses)),
        (SWIFT, swift_source(statuses)),
        (DART, dart_source(statuses)),
    ]
}

/// The status numbers a generated table lists, one row each. Grouped rows such as
/// `7, 14 ->` are reported so that every fold stays an explicit row.
fn table_rows(
    source: &str,
    start: &str,
    row: fn(&str) -> Option<&str>,
    end: &str,
) -> Result<Vec<u32>, String> {
    let at = source
        .find(start)
        .ok_or_else(|| format!("missing table {start}"))?;
    let mut numbers = Vec::new();
    for line in source[at..].lines().skip(1) {
        let line = line.trim_start();
        if line.starts_with(end) {
            return std::result::Result::Ok(numbers);
        }
        let Some(number) = row(line) else {
            return Err(format!("{start}: unexpected row {line}"));
        };
        numbers.push(
            number
                .parse()
                .map_err(|_| format!("{start}: grouped or malformed row {line}"))?,
        );
    }
    Err(format!("unterminated table {start}"))
}

fn kotlin_row(line: &str) -> Option<&str> {
    line.split_once(" -> ").map(|(number, _)| number)
}

fn kotlin_list_row(line: &str) -> Option<&str> {
    line.strip_prefix("VaultNativeStatusRow(")?
        .split_once(',')
        .map(|(number, _)| number)
}

fn swift_row(line: &str) -> Option<&str> {
    line.strip_prefix("case ")?
        .split_once(':')
        .map(|(number, _)| number)
}

fn swift_list_row(line: &str) -> Option<&str> {
    line.strip_prefix("VaultNativeStatusRow(status: ")?
        .split_once(',')
        .map(|(number, _)| number)
}

/// Dart values are `name(number, ...)`, on one line or split one argument per line.
fn dart_rows(source: &str) -> Result<Vec<u32>, String> {
    let body = source
        .split_once("enum VaultNativeStatus {")
        .and_then(|(_, rest)| rest.split_once("const VaultNativeStatus("))
        .ok_or("missing enum VaultNativeStatus")?
        .0;
    let flat: String = body.split_whitespace().collect();
    let mut numbers = Vec::new();
    for value in flat.split("),").flat_map(|value| value.split(");")) {
        if value.is_empty() {
            continue;
        }
        let (_, rest) = value
            .split_once('(')
            .ok_or_else(|| format!("malformed enum value {value}"))?;
        let number = rest.split_once(',').map_or(rest, |(number, _)| number);
        numbers.push(
            number
                .parse()
                .map_err(|_| format!("malformed enum value {value}"))?,
        );
    }
    std::result::Result::Ok(numbers)
}

/// Every Rust status must be an explicit row of every generated table, exactly once.
fn missing_rows(path: &str, source: &str) -> Vec<String> {
    let mut tables: Vec<(String, Result<Vec<u32>, String>)> = Vec::new();
    let mut table = |start: String, row: fn(&str) -> Option<&str>, end: &str| {
        let rows = table_rows(source, &start, row, end);
        tables.push((start, rows));
    };
    if path == KOTLIN {
        table(
            "internal val vaultNativeStatusRows = listOf(".into(),
            kotlin_list_row,
            ")",
        );
        for site in KOTLIN_SITES {
            table(
                format!("internal fun {}(status: Int)", site.kotlin),
                kotlin_row,
                "else ->",
            );
        }
    } else if path == SWIFT {
        table(
            "static let rows: [VaultNativeStatusRow] = [".into(),
            swift_list_row,
            "]",
        );
        table("    switch status {".into(), swift_row, "default:");
    } else {
        tables.push(("enum VaultNativeStatus".into(), dart_rows(source)));
    }
    let expected: BTreeSet<u32> = ALL.iter().map(|status| *status as u32).collect();
    let mut errors = Vec::new();
    for (start, rows) in tables {
        match rows {
            Err(error) => errors.push(format!("{path}: {error}")),
            std::result::Result::Ok(numbers) => {
                let listed: BTreeSet<u32> = numbers.iter().copied().collect();
                if listed.len() != numbers.len() {
                    errors.push(format!("{path}: {start} lists a status twice"));
                }
                for number in expected.difference(&listed) {
                    errors.push(format!(
                        "{path}: {start} has no row for Rust status {number}"
                    ));
                }
                for number in listed.difference(&expected) {
                    errors.push(format!(
                        "{path}: {start} lists {number}, which is not a Rust status"
                    ));
                }
            }
        }
    }
    errors
}

fn root() -> std::path::PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../..")
}

#[test]
fn all_lists_each_rust_status_in_declaration_order() {
    let source = include_str!("../native_api.rs");
    let body = source
        .split_once("pub enum VaultNativeStatus {")
        .and_then(|(_, rest)| rest.split_once("\n}"))
        .expect("VaultNativeStatus declaration")
        .0;
    let declared: Vec<(String, u32)> = body
        .lines()
        .filter_map(|line| line.trim().strip_suffix(','))
        .map(|line| {
            let (name, value) = line.split_once(" = ").expect("explicit discriminant");
            (name.to_owned(), value.parse().expect("u32 discriminant"))
        })
        .collect();
    let listed: Vec<_> = ALL
        .iter()
        .map(|status| (name(*status), *status as u32))
        .collect();
    assert_eq!(listed, declared);
}

#[test]
fn refusal_failures_are_their_cause_keys() {
    for status in ALL {
        let (category, failure) = canonical(status);
        assert_eq!(
            category == Category::Refusal,
            status.refusal_name().is_some()
        );
        if category == Category::Refusal {
            assert_eq!(failure, status.refusal_name());
        }
        // A site that owns a status reports a failure the status actually has.
        for site in KOTLIN_SITES {
            if (site.action)(status) == Action::Own {
                assert!(failure.is_some(), "{} owns {status:?}", site.kotlin);
            }
        }
    }
}

#[test]
fn native_status_tables_match_rust() {
    for (path, source) in sources(&ALL) {
        assert_eq!(missing_rows(path, &source), Vec::<String>::new());
        crate::adapter_contracts::check_file(&root().join(path), source.as_bytes());
        let live = std::fs::read_to_string(root().join(path)).unwrap();
        assert_eq!(missing_rows(path, &live), Vec::<String>::new());
    }
}

#[test]
fn native_status_tables_reject_a_missing_or_folded_row() {
    let live = sources(&ALL);
    // A status the generator dropped is missing from every table and changes every file.
    let dropped: Vec<_> = ALL
        .into_iter()
        .filter(|status| *status != OrchardInflow)
        .collect();
    for ((path, live), (_, source)) in live.iter().zip(sources(&dropped)) {
        assert_ne!(live, &source, "{path} does not pin status 28");
        let errors = missing_rows(path, &source);
        assert!(
            !errors.is_empty(),
            "{path} accepted a table without status 28"
        );
        assert!(
            errors.iter().all(|error| error.contains("Rust status 28")),
            "{errors:?}"
        );
    }
    // A row deleted from, or folded into another row of, a generated file fails the check.
    for (path, source) in &live {
        let rows: Vec<_> = source
            .lines()
            .enumerate()
            .filter(|(_, line)| {
                line.contains("// OrchardInflow") || line.trim_start().starts_with("orchardInflow(")
            })
            .map(|(index, _)| index)
            .collect();
        assert!(!rows.is_empty(), "{path} has no status 28 row");
        for row in rows {
            let lines: Vec<_> = source.lines().collect();
            let deleted = lines
                .iter()
                .enumerate()
                .filter(|(index, _)| *index != row)
                .map(|(_, line)| *line)
                .collect::<Vec<_>>()
                .join("\n");
            assert!(
                !missing_rows(path, &deleted).is_empty(),
                "{path}:{row} deletion passed"
            );
        }
    }
    let folded = live[0].1.replacen(
        "    14 -> VaultFailureCode.UNAVAILABLE // ViewingUnavailable\n",
        "",
        1,
    );
    let folded = folded.replacen(
        "    7 -> VaultFailureCode.UNAVAILABLE",
        "    7, 14 -> VaultFailureCode.UNAVAILABLE",
        1,
    );
    assert_ne!(folded, live[0].1);
    assert!(
        missing_rows(KOTLIN, &folded)
            .iter()
            .any(|error| error.contains("grouped or malformed row")),
    );
}
