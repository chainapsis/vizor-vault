//! Fixed native records only. C layout includes alignment, JNI never includes padding.
//! Variable-length payloads and credential capabilities keep their bounded, erasing owners.
use crate::adapter_contracts::{check, check_file};
use Kind::*;
use serde_json::json;
use std::{fmt::Write, path::Path};

enum Kind {
    Word,
    Wide,
    Status,
}
struct Packet {
    name: &'static str,
    fields: &'static [(&'static str, Kind)],
}

macro_rules! packet {
    (u32) => { Word };
    (u64) => { Wide };
    (VaultNativeStatus) => { Status };
    ($name:ident, $($field:ident: $ty:ident),+ $(,)?) => {
        Packet { name: stringify!($name), fields: &[$((stringify!($field), packet!($ty))),+] }
    }
}

const PACKETS: &[Packet] = &[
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
            let bits = if matches!(ty, Wide) { 64 } else { 32 };
            let note = match (*name, *field) {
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
    let mut test = format!(
        "{package}import org.junit.Assert.*\nimport org.junit.Test\n\ninternal class VaultNativePacketsSentinelTest {{\n"
    );
    let mut rust = notice.to_string();
    let mut vectors = Vec::new();
    for Packet { name, fields } in PACKETS {
        let size: usize = fields
            .iter()
            .map(|(_, t)| if matches!(t, Wide) { 8 } else { 4 })
            .sum();
        let mut offset = 0;
        let mut reads = String::new();
        let mut checks = String::new();
        let mut values = String::new();
        let mut bytes = Vec::new();
        let mut entries = Vec::new();
        let mut layout = String::new();
        let mut native: usize = 0;
        let mut align = 4;
        writeln!(kt, "\ninternal data class {name}Packet(").unwrap();
        writeln!(rust,"\nimpl crate::Vault{name} {{\n    pub(crate) fn android_packet(&self) -> [u8; {size}] {{\n        let mut out = [0; {size}];").unwrap();
        for (i, (field, ty)) in fields.iter().enumerate() {
            let key = camel(field);
            let (width, kind, get, rty) = match ty {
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
                Word => 0x1020_3040 + i as u64,
                Wide => 0x1122_3344_5566_7700 + i as u64,
            };
            let literal = if matches!(ty, Status) {
                "crate::VaultNativeStatus::InvalidInput".to_owned()
            } else {
                sentinel.to_string()
            };
            writeln!(values, "        {field}: {literal},").unwrap();
            bytes.extend_from_slice(&sentinel.to_be_bytes()[8 - width..]);
            entries.push(json!({"name":field,"offset":offset,"width":width,"value":sentinel}));
            writeln!(
                checks,
                "        assertEquals({sentinel}L, value.{key}.toLong())"
            )
            .unwrap();
            offset = end;
        }
        let hex = bytes.iter().map(|b| format!("{b:02x}")).collect::<String>();
        let c_size = native.next_multiple_of(align);
        vectors.push(json!({"name":name,"fields":entries,"hex":hex,"c_size":c_size}));
        writeln!(rust,"        out\n    }}\n}}\nconst _: () = {{\n{layout}    assert!(std::mem::size_of::<crate::Vault{name}>() == {c_size});\n}};").unwrap();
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
                val b = ByteBuffer.wrap(bytes).order(ByteOrder.BIG_ENDIAN)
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
        &root.join("crates/vault-mobile/src/vault_android/generated_packets.rs"),
        rust.as_bytes(),
    );
}
