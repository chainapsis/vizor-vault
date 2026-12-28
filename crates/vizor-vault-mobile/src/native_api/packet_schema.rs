//! Fixed native records only. C layout includes alignment, JNI uses only explicit wire padding.
//! Variable-length payloads and credential capabilities keep their bounded, erasing owners.
use crate::adapter_contracts::{check, check_file};
use Kind::*;
use serde_json::json;
use std::{fmt::Write, path::Path};

enum Kind {
    Word,
    Wide,
    Status,
    Token,
}
struct Packet {
    name: &'static str,
    fields: &'static [(&'static str, Kind)],
}

macro_rules! packet {
    (VaultNativeToken) => { Token };
    (u32) => { Word };
    (u64) => { Wide };
    (VaultNativeStatus) => { Status };
    ($name:ident, $($field:ident: $ty:ident),+ $(,)?) => {
        Packet { name: stringify!($name), fields: &[$((stringify!($field), packet!($ty))),+] }
    }
}

const PACKETS: &[Packet] = &[
    packet!(CredentialSnapshot, ticket: u64, action: u32, revision: u32, outcome: u32, flags: u32, retry_delay_ms: u64),
    packet!(CredentialPrompt, purpose: u32, method: u32, feedback: u32, reserved: u32, delay_ms: u64),
    packet!(SettingsSnapshot, ticket: u64, operation: u32, action: u32, target: u32, revision: u32, outcome: u32, flags: u32, retry_delay_ms: u64),
    packet!(SettingsPrompt, method: u32, feedback: u32, reserved: u32, reserved2: u32, delay_ms: u64),
    packet!(PresentationWriteSnapshot, ticket: u64, action: u32, revision: u32, outcome: u32, flags: u32, retry_delay_ms: u64),
    packet!(SetupSnapshot, ticket: u64, phase: u32, action: u32, revision: u32, outcome: u32, mode: u32, method: u32, feedback: u32, round: u32, tries_left: u32, quiz_end: u32, cleanup: u32, refusal: u32, flags: u32, saving_revision: u32, reserved: u32, retry_delay_ms: u64, public_phase: u32, public_revision: u32, permitted_actions: u32),
    packet!(PassphraseAccountSnapshot, ticket: u64, phase: u32, action: u32, revision: u32, outcome: u32, feedback: u32, flags: u32, close_ticket: u64, reserved: u64, retry_delay_ms: u64),
    packet!(AdditionSnapshot, ticket: u64, phase: u32, action: u32, revision: u32, outcome: u32, flags: u32, reserved: u32, retry_delay_ms: u64),
    packet!(PermissionSnapshot, ticket: u64, phase: u32, request_code: u32, outcome: u32),
    packet!(SessionSnapshotResult, status: VaultNativeStatus, selection: u32, hidden: u32, fault: u32, revision: u64, generation: u64, kind: u32, flags: u32),
    packet!(WalletContextCheckResult, status: VaultNativeStatus, required: u32, kind: u32, reserved: u32, generation: u64),
    packet!(PrivacyCoverResult, status: VaultNativeStatus, reply: u32, owner: u64, cover_epoch: u64, selection_epoch: u64, state: u32, flags: u32),
    packet!(SessionTransitionResult, status: VaultNativeStatus, flags: u32, ticket: u64, revision: u64, generation: u64, wallet_epoch: u64),
    packet!(FlowSnapshot, status: u32, kind: u32, phase: u32, revision: u32, unique_fragments: u32, expected_fragments: u32, guidance: u32, detected_network: u32, refusal: u32, flags: u32),
    packet!(PolicyResult, status: VaultNativeStatus, value: u32, flags: u32),
    packet!(AppearanceTicket, status: VaultNativeStatus, ticket: u64, deadline_ms: u64),
    packet!(AppearanceResult, status: VaultNativeStatus, outcome: u32, theme: u32, apply: u32),
    packet!(RetirementResult, status: VaultNativeStatus, outcome: u32, reserved: u32),
    packet!(NetworkSwitchResult, status: VaultNativeStatus, token: VaultNativeToken, requires_read: u32),
    packet!(PassphraseContextStateResult, status: VaultNativeStatus, kind: u32, generation: u64),
    packet!(RevealReadResult, status: VaultNativeStatus, outcome: u32, revision: u32),
    packet!(NetworkStateResult, status: VaultNativeStatus, network: u32, epoch: u64),
    packet!(LifecycleResult, status: VaultNativeStatus, effects: u32, dirty_owners: u32, reply: u32, flags: u32, ticket: u64, wake_ms: u64),
    packet!(ProtectedSnapshot, ticket: u64, intent: u32, phase: u32, action: u32, revision: u32, outcome: u32, flags: u32, deadline_ms: u64, retry_delay_ms: u64),
    packet!(SwitchSnapshot, ticket: u64, target: u32, phase: u32, action: u32, revision: u32, outcome: u32, flags: u32, deadline_ms: u64, retry_delay_ms: u64),
    packet!(RevealSnapshot, ticket: u64, intent: u32, phase: u32, action: u32, revision: u32, outcome: u32, flags: u32, deadline_ms: u64, retry_delay_ms: u64),
    packet!(CameraSnapshot, ticket: u64, consumer_epoch: u64, phase: u32, purpose: u32, actions: u32, refusal: u32, revision: u32, fault: u32),
    packet!(CameraFrameResult, status: u32, effects: u32, dirty_owners: u32, reply: u32, flags: u32, ticket: u64, wake_ms: u64, outcome: u32, error: u32, error_status: u32, purpose: u32, claim: u64, unique_fragments: u32, expected_fragments: u32),
];

pub(super) fn header(source: &str) -> String {
    const START: &str = "/* BEGIN generated packets */";
    const END: &str = "/* END generated packets */";
    let (prefix, rest) = source.split_once(START).unwrap();
    let (_, suffix) = rest.split_once(END).unwrap();
    let mut out = format!("{prefix}{START}\n");
    for Packet { name, fields } in PACKETS {
        writeln!(out, "typedef struct Vault{name} {{").unwrap();
        for (field, ty) in *fields {
            if matches!(ty, Token) {
                writeln!(out, "  VaultNativeToken {field};").unwrap();
                continue;
            }
            let bits = if matches!(ty, Wide) { 64 } else { 32 };
            let note = match (*name, *field) {
                ("PassphraseContextStateResult", "kind") => {
                    " /* 0 unavailable, 1 base, 2 passphrase-derived */"
                }
                ("PassphraseContextStateResult", "generation") => {
                    " /* process-local viewing identity, not authorization */"
                }
                ("CredentialSnapshot", "ticket") => {
                    " /* credential flow ticket; zero for an unknown ticket */"
                }
                ("CredentialSnapshot", "action") => " /* ordered VAULT_CREDENTIAL_ACTION_* bits */",
                ("CredentialSnapshot", "revision") => {
                    " /* action revision acknowledged by vault_credential_ack_action */"
                }
                ("CredentialSnapshot", "outcome") => {
                    " /* VAULT_CREDENTIAL_OUTCOME_*; 0 while active */"
                }
                ("CredentialSnapshot", "flags") => " /* VAULT_CREDENTIAL_FLAG_* */",
                ("CredentialSnapshot", "retry_delay_ms") => {
                    " /* 0 run now; >0 wait this long, then WAKE */"
                }
                ("CredentialPrompt", "purpose") => " /* VAULT_CREDENTIAL_PURPOSE_* */",
                ("CredentialPrompt", "method") => " /* VAULT_CREDENTIAL_METHOD_* */",
                ("CredentialPrompt", "feedback") => " /* VAULT_CREDENTIAL_FEEDBACK_* */",
                ("CredentialPrompt", "reserved") => " /* zero */",
                ("CredentialPrompt", "delay_ms") => " /* remaining delay */",
                ("SettingsSnapshot", "operation") => " /* VAULT_SETTINGS_OPERATION_* */",
                ("SettingsSnapshot", "action") => " /* VAULT_SETTINGS_ACTION_* */",
                ("SettingsSnapshot", "target") => {
                    " /* VAULT_SETTINGS_POLICY_* for a policy write */"
                }
                ("SettingsSnapshot", "revision") => {
                    " /* action revision for every result and acknowledgement */"
                }
                ("SettingsSnapshot", "outcome") => {
                    " /* VAULT_SETTINGS_OUTCOME_*; zero while active */"
                }
                ("SettingsSnapshot", "flags") => " /* VAULT_SETTINGS_FLAG_* */",
                ("SettingsSnapshot", "retry_delay_ms") => {
                    " /* 0 run now; >0 wait this long, then WAKE */"
                }
                ("SettingsPrompt", "method") => " /* credential method */",
                ("SettingsPrompt", "feedback") => " /* VAULT_SETTINGS_FEEDBACK_* */",
                ("PresentationWriteSnapshot", "action") => {
                    " /* VAULT_PRESENTATION_WRITE_ACTION_* */"
                }
                ("PresentationWriteSnapshot", "outcome") => {
                    " /* VAULT_PRESENTATION_WRITE_OUTCOME_* */"
                }
                ("PresentationWriteSnapshot", "flags") => " /* VAULT_PRESENTATION_WRITE_FLAG_* */",
                ("PresentationWriteSnapshot", "retry_delay_ms") => {
                    " /* 0 run now; >0 wait this long, then WAKE */"
                }
                ("SetupSnapshot", "ticket") => {
                    " /* setup flow ticket; zero for an unknown ticket */"
                }
                ("SetupSnapshot", "phase") => " /* VAULT_SETUP_PHASE_* */",
                ("SetupSnapshot", "action") => " /* ordered VAULT_SETUP_ACTION_* bit */",
                ("SetupSnapshot", "revision") => {
                    " /* action revision acknowledged by vault_setup_ack */"
                }
                ("SetupSnapshot", "outcome") => " /* VAULT_SETUP_OUTCOME_* */",
                ("SetupSnapshot", "mode") => " /* VAULT_SETUP_MODE_* */",
                ("SetupSnapshot", "method") => " /* VAULT_SETUP_METHOD_* */",
                ("SetupSnapshot", "feedback") => " /* VAULT_SETUP_FEEDBACK_* */",
                ("SetupSnapshot", "round") => " /* quiz round 1..=24; zero outside quizReady */",
                ("SetupSnapshot", "tries_left") => {
                    " /* quiz tries 1..=3; zero outside quizReady */"
                }
                ("SetupSnapshot", "quiz_end") => " /* 0 or the winning native cause */",
                ("SetupSnapshot", "cleanup") => " /* 0 none, 1 settled, 2 uncertain */",
                ("SetupSnapshot", "refusal") => " /* VAULT_SETUP_REFUSAL_* when failed */",
                ("SetupSnapshot", "flags") => " /* VAULT_SETUP_FLAG_* */",
                ("SetupSnapshot", "saving_revision") => " /* revision that entered saving */",
                ("SetupSnapshot", "reserved") => " /* zero */",
                ("SetupSnapshot", "retry_delay_ms") => {
                    " /* 0 run now; >0 wait this long, then WAKE */"
                }
                ("PassphraseAccountSnapshot", "phase") => " /* VAULT_PASSPHRASE_ACCOUNT_PHASE_* */",
                ("PassphraseAccountSnapshot", "action") => {
                    " /* VAULT_PASSPHRASE_ACCOUNT_ACTION_* */"
                }
                ("PassphraseAccountSnapshot", "outcome") => {
                    " /* VAULT_PASSPHRASE_ACCOUNT_OUTCOME_* */"
                }
                ("PassphraseAccountSnapshot", "feedback") => {
                    " /* VAULT_PASSPHRASE_ACCOUNT_FEEDBACK_* */"
                }
                ("PassphraseAccountSnapshot", "flags") => " /* VAULT_PASSPHRASE_ACCOUNT_FLAG_* */",
                ("PassphraseAccountSnapshot", "retry_delay_ms") => {
                    " /* 0 run now; >0 wait this long, then WAKE */"
                }
                ("AdditionSnapshot", "phase") => " /* VAULT_ADDITION_PHASE_* */",
                ("AdditionSnapshot", "action") => " /* VAULT_ADDITION_ACTION_* */",
                ("AdditionSnapshot", "outcome") => " /* VAULT_ADDITION_OUTCOME_* */",
                ("AdditionSnapshot", "flags") => " /* VAULT_ADDITION_FLAG_* */",
                ("AdditionSnapshot", "retry_delay_ms") => {
                    " /* 0 run now; >0 wait this long, then WAKE */"
                }
                ("PermissionSnapshot", "phase") => " /* VAULT_PERMISSION_PHASE_* */",
                ("PermissionSnapshot", "request_code") => {
                    " /* Android requestPermissions code; 0 when unused */"
                }
                ("PermissionSnapshot", "outcome") => {
                    " /* REPLY_PERMISSION_* or INTERRUPTED; 0 until complete */"
                }
                ("FlowSnapshot", "kind") => " /* VAULT_UNIFIED_KIND_* */",
                ("FlowSnapshot", "phase") => " /* VAULT_FLOW_* or VAULT_UNIFIED_PHASE_* */",
                ("FlowSnapshot", "revision") => " /* selected mailbox revision, 0 without one */",
                ("FlowSnapshot", "guidance") => " /* VAULT_FLOW_CODE_* */",
                ("FlowSnapshot", "refusal") => " /* native status, or 0 */",
                ("FlowSnapshot", "flags") => " /* VAULT_FLOW_FLAG_* */",
                ("PolicyResult", "flags") => " /* VAULT_SECURITY_FLAG_LOG_FLUSH */",
                ("AppearanceResult", "outcome") => " /* VAULT_APPEARANCE_OUTCOME_* */",
                ("AppearanceResult", "theme") => " /* VAULT_APPEARANCE_THEME_* */",
                ("AppearanceResult", "apply") => {
                    " /* one only for a current, in-budget observed palette */"
                }
                ("RetirementResult", "outcome") => " /* VAULT_RETIREMENT_OUTCOME_* */",

                ("CameraSnapshot", "ticket") => " /* camera id; zero without a capture */",
                ("CameraSnapshot", "phase") => " /* VAULT_CAMERA_PHASE_* */",
                ("CameraSnapshot", "purpose") => " /* VAULT_CAMERA_PURPOSE_* */",
                ("CameraSnapshot", "actions") => " /* ordered VAULT_CAMERA_ACTION_* bits */",
                ("CameraSnapshot", "refusal") => " /* VaultNativeStatus value or 0 */",
                ("CameraSnapshot", "revision") => {
                    " /* action revision acknowledged by CAMERA_EFFECTS_DONE */"
                }
                ("CameraSnapshot", "fault") => " /* VAULT_CAMERA_FAULT_* */",
                ("CameraFrameResult", "status") => " /* VaultNativeStatus value */",
                ("CameraFrameResult", "effects") => " /* lifecycle effects for the routed flow */",
                ("CameraFrameResult", "reply") => " /* lifecycle reply */",
                ("CameraFrameResult", "flags") => " /* lifecycle flags */",
                ("CameraFrameResult", "ticket") => " /* lifecycle ticket, when any */",
                ("CameraFrameResult", "wake_ms") => " /* lifecycle wake */",
                ("CameraFrameResult", "outcome") => {
                    " /* VAULT_CAMERA_FRAME_*; 1 ignored, 2 paused, 3 progress, 4 terminal, 5 busy, 6 duplicate, 7 unsupported, 8 fatal, 9 error */"
                }
                ("CameraFrameResult", "error") => " /* VAULT_CAMERA_FRAME_ERROR_* for FATAL */",
                ("CameraFrameResult", "error_status") => " /* VaultNativeStatus for round ERROR */",
                ("CameraFrameResult", "purpose") => {
                    " /* VAULT_CAMERA_PURPOSE_* admitted purpose or 0 */"
                }
                ("CameraFrameResult", "claim") => " /* nonzero exact in-flight delivery claim */",
                ("CameraFrameResult", "unique_fragments") => {
                    " /* request-review progress when routed */"
                }
                ("CameraFrameResult", "expected_fragments") => {
                    " /* request-review progress when routed */"
                }
                ("LifecycleResult", "effects") => " /* VAULT_LIFECYCLE_EFFECT_* */",
                ("LifecycleResult", "reply") => {
                    " /* VAULT_LIFECYCLE_REPLY_* for the asked ticket, 0 while it waits */"
                }
                ("LifecycleResult", "flags") => " /* VAULT_LIFECYCLE_FLAG_* */",
                ("LifecycleResult", "ticket") => {
                    " /* a USER_LOCK, CLOSE_HIDDEN or SETTLE that waits; else 0 */"
                }
                ("LifecycleResult", "wake_ms") => {
                    " /* 0: keep the timer; else replace it with WAKE in this many ms */"
                }
                _ => "",
            };
            writeln!(out, "  uint{bits}_t {field};{note}").unwrap();
        }
        // JNI appends the payload itself. Only C callers receive an explicit length.
        if *name == "RevealReadResult" {
            writeln!(out, "  size_t bytes_written;").unwrap();
        }
        writeln!(out, "}} Vault{name};\n").unwrap();
    }
    format!("{out}{END}{suffix}")
}

fn camel(field: &str) -> String {
    let mut words = field.split('_');
    let mut name = words.next().unwrap().to_owned();
    for word in words {
        name.push_str(&word[..1].to_uppercase());
        name.push_str(&word[1..]);
    }
    name
}

pub(super) fn contracts(root: &Path) {
    let notice = "// Generated by packet_schema.rs. Do not edit.\n";
    let package = format!("{notice}package com.keplr.vizor.vault\n\n");
    let mut kt = format!("{package}import java.nio.ByteBuffer\nimport java.nio.ByteOrder\n");
    kt.push_str(
        r#"
/** Borrow the original wire bytes. Callers retain ownership and erase on exit. */
internal fun ByteArray.packetReader(offset: Int = 0, length: Int = size - offset): ByteBuffer =
    ByteBuffer.wrap(this, offset, length).order(ByteOrder.BIG_ENDIAN)
"#,
    );
    let mut test = format!(
        "{package}import org.junit.Assert.*\nimport org.junit.Test\n\ninternal class VaultNativePacketsSentinelTest {{\n"
    );
    let mut rust = notice.to_string();
    let mut vectors = Vec::new();
    for Packet { name, fields } in PACKETS {
        let size: usize = fields
            .iter()
            .map(|(_, t)| match t {
                Wide => 8,
                Token => 32,
                _ => 4,
            })
            .sum::<usize>()
            + if *name == "SetupSnapshot" { 4 } else { 0 };
        let mut offset = 0;
        let mut reads = String::new();
        let mut checks = String::new();
        let mut values = String::new();
        let mut bytes = Vec::new();
        let mut entries = Vec::new();
        let mut layout = String::new();
        let mut native: usize = 0;
        let mut align = 4;
        let sensitive = fields.iter().any(|(_, ty)| matches!(ty, Token));
        let class = if sensitive { "class" } else { "data class" };
        writeln!(kt, "\ninternal {class} {name}Packet(").unwrap();
        // Android consumes only phase/refusal from FlowSnapshot as a single jlong.
        let cfg = if matches!(*name, "FlowSnapshot" | "ProtectedSnapshot") {
            "#[cfg(test)]\n    "
        } else {
            ""
        };
        let (output, init) = if sensitive {
            (
                format!("zeroize::Zeroizing<[u8; {size}]>"),
                format!("zeroize::Zeroizing::new([0; {size}])"),
            )
        } else {
            (format!("[u8; {size}]"), format!("[0; {size}]"))
        };
        writeln!(rust,"\nimpl crate::Vault{name} {{\n    {cfg}pub(crate) fn android_packet(&self) -> {output} {{\n        let mut out = {init};").unwrap();
        for (i, (field, ty)) in fields.iter().enumerate() {
            let key = camel(field);
            let (width, kind, get, rty) = match ty {
                Token => {
                    let end = offset + 32;
                    writeln!(layout, "    assert!(std::mem::offset_of!(crate::Vault{name}, {field}) == {native});").unwrap();
                    writeln!(
                        rust,
                        "        out[{offset}..{end}].copy_from_slice(&self.{field}.bytes);"
                    )
                    .unwrap();
                    writeln!(kt, "    val {key}: ByteArray,").unwrap();
                    writeln!(
                        reads,
                        "                    {key} = ByteArray(32).also(b::get),"
                    )
                    .unwrap();
                    let token: Vec<u8> = (128..160).collect();
                    writeln!(
                        values,
                        "        {field}: crate::VaultNativeToken {{ bytes: {token:?} }},"
                    )
                    .unwrap();
                    writeln!(checks, "        assertArrayEquals(ByteArray(32) {{ (128 + it).toByte() }}, value.{key})").unwrap();
                    for (index, byte) in token.iter().enumerate() {
                        entries.push(json!({"name":format!("{field}[{index}]"),"offset":offset+index,"width":1,"value":byte}));
                    }
                    bytes.extend(token);
                    offset = end;
                    native += 32;
                    continue;
                }
                Wide => (8, "Long", "long", "u64"),
                Word => (4, "Int", "int", "u32"),
                Status => (4, "Int", "int", "crate::VaultNativeStatus"),
            };
            align = align.max(width);
            native = native.next_multiple_of(width);
            writeln!(
                layout,
                "    assert!(std::mem::offset_of!(crate::Vault{name}, {field}) == {native});"
            )
            .unwrap();
            native += width;
            // The setup transport reserves one alignment word before retry_delay_ms.
            let get = if *name == "SetupSnapshot" && *field == "retry_delay_ms" {
                bytes.extend_from_slice(&[0; 4]);
                offset += 4;
                "apply { int }.long"
            } else {
                get
            };
            let end = offset + width;
            let cast = if matches!(ty, Status) { " as u32" } else { "" };
            writeln!(rust, "        let value: {rty} = self.{field};").unwrap();
            let expr = if cast.is_empty() {
                "value"
            } else {
                "(value as u32)"
            };
            writeln!(
                rust,
                "        out[{offset}..{end}].copy_from_slice(&{expr}.to_be_bytes());"
            )
            .unwrap();
            writeln!(kt, "    val {key}: {kind},").unwrap();
            writeln!(reads, "                    {key} = b.{get},").unwrap();
            let sentinel = match ty {
                Status => crate::VaultNativeStatus::InvalidInput as u64,
                Token => unreachable!("tokens are serialized as opaque bytes"),
                Word => 0x1020_3040 + i as u64 + ((i as u64 % 2) << 31),
                Wide => 0x1122_3344_5566_7700 + i as u64 + (((i as u64 + 1) % 2) << 63),
            };
            let literal = if matches!(ty, Status) {
                "crate::VaultNativeStatus::InvalidInput".to_owned()
            } else {
                sentinel.to_string()
            };
            writeln!(values, "        {field}: {literal},").unwrap();
            bytes.extend_from_slice(&sentinel.to_be_bytes()[8 - width..]);
            entries.push(json!({"name":field,"offset":offset,"width":width,"value":sentinel}));
            let signed = if width == 4 {
                sentinel as i32 as i64
            } else {
                sentinel as i64
            };
            writeln!(
                checks,
                "        assertEquals({signed}L, value.{key}.toLong())"
            )
            .unwrap();
            offset = end;
        }
        let hex = bytes.iter().map(|b| format!("{b:02x}")).collect::<String>();
        let c_size = if *name == "RevealReadResult" {
            writeln!(values, "        bytes_written: 0,").unwrap();
            writeln!(layout, "    assert!(std::mem::offset_of!(crate::Vault{name}, bytes_written) == {native}usize.next_multiple_of(std::mem::align_of::<usize>()));").unwrap();
            // Fixtures describe the 64-bit C ABI, independently of the generator host.
            native.next_multiple_of(8) + 8
        } else {
            native.next_multiple_of(align)
        };
        let size_check = if *name == "RevealReadResult" {
            format!(
                "{native}usize.next_multiple_of(std::mem::align_of::<usize>()) + std::mem::size_of::<usize>()"
            )
        } else {
            c_size.to_string()
        };
        vectors.push(json!({"name":name,"fields":entries,"hex":hex,"c_size":c_size}));
        writeln!(rust,"        out\n    }}\n}}\nconst _: () = {{\n{layout}    assert!(std::mem::size_of::<crate::Vault{name}>() == {size_check});\n}};").unwrap();
        writeln!(rust,"#[test]\nfn sentinel_{}() {{\n    let value = crate::Vault{name} {{\n{values}    }};\n    assert_eq!(value.android_packet().as_slice(), &{bytes:?});\n}}",name.to_lowercase()).unwrap();
        writeln!(
            kt,
            ") {{
    companion object {{
        const val BYTE_SIZE = {size}
        fun decode(bytes: ByteArray?): {name}Packet? {{
            if (bytes == null) return null
            try {{
                if (bytes.size != BYTE_SIZE) return null
                val b = bytes.packetReader()
                return {name}Packet(
{reads}                )
            }} finally {{
                bytes.fill(0)
            }}
        }}
    }}
}}"
        )
        .unwrap();
        writeln!(
            test,
            "    @Test fun decode{name}() {{
        val bytes = \"{hex}\".chunked(2).map {{ it.toInt(16).toByte() }}.toByteArray()
        for (length in listOf(bytes.size - 1, bytes.size + 1)) {{
            val bad = bytes.copyOf(length)
            assertNull({name}Packet.decode(bad))
            assertArrayEquals(ByteArray(length), bad)
        }}
        val value = requireNotNull({name}Packet.decode(bytes))
        assertArrayEquals(ByteArray(bytes.size), bytes)
{checks}    }}"
        )
        .unwrap();
    }
    test.push_str("}\n");
    check(
        "packet-sentinels.json",
        json!({"public_fixture":true,"normalized_fields":[],"packets":vectors}),
    );
    let android = root.join("app/android/app/src");
    check_file(
        &android.join("main/kotlin/com/keplr/vizor/vault/VaultNativePackets.kt"),
        kt.as_bytes(),
    );
    check_file(
        &android.join("test/kotlin/com/keplr/vizor/vault/VaultNativePacketsSentinelTest.kt"),
        test.as_bytes(),
    );
    check_file(
        &root.join("crates/vizor-vault-mobile/src/vault_android/generated_packets.rs"),
        rust.as_bytes(),
    );
}
