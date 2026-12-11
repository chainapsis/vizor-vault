//! The single vault-name rule. Native code checks only transport bounds.

use unicode_segmentation::UnicodeSegmentation;

/// UTF-8 bytes in the fixed slot name field.
pub const WALLET_NAME_MAX_BYTES: usize = 128;
/// Extended grapheme clusters (Unicode 16.0), the same cap Flutter applies.
pub const WALLET_NAME_MAX_CHARS: usize = 20;

/// Unicode 16.0 general category Cf, generated from the UCD. ZWJ (U+200D)
/// is allowed separately for emoji sequences. Marks, including variation
/// selectors, are not format characters.
const FORMAT: &[(u32, u32)] = &[
    (0x00AD, 0x00AD),
    (0x0600, 0x0605),
    (0x061C, 0x061C),
    (0x06DD, 0x06DD),
    (0x070F, 0x070F),
    (0x0890, 0x0891),
    (0x08E2, 0x08E2),
    (0x180E, 0x180E),
    (0x200B, 0x200F),
    (0x202A, 0x202E),
    (0x2060, 0x2064),
    (0x2066, 0x206F),
    (0xFEFF, 0xFEFF),
    (0xFFF9, 0xFFFB),
    (0x110BD, 0x110BD),
    (0x110CD, 0x110CD),
    (0x13430, 0x1343F),
    (0x1BCA0, 0x1BCA3),
    (0x1D173, 0x1D17A),
    (0xE0001, 0xE0001),
    (0xE0020, 0xE007F),
];

/// Unassigned Default_Ignorable_Code_Point ranges (Unicode 16.0). Renderers
/// hide them if they are ever assigned. Other unassigned scalars stay visible.
const RESERVED_IGNORABLE: &[(u32, u32)] = &[
    (0x2065, 0x2065),
    (0xFFF0, 0xFFF8),
    (0xE0000, 0xE0000),
    (0xE0002, 0xE001F),
    (0xE0080, 0xE00FF),
    (0xE01F0, 0xE0FFF),
];

/// Empty selects the default name. Otherwise the name is NFC, has no leading
/// or trailing whitespace and contains no control, format (except ZWJ), line
/// or paragraph separator, private-use, noncharacter or reserved
/// default-ignorable scalar.
pub fn is_valid_wallet_name(name: &str) -> bool {
    valid_contents(name) && name.graphemes(true).count() <= WALLET_NAME_MAX_CHARS
}

/// TestFlight names may exceed today's input limit. Validate the entire stored
/// name first, then project a bounded prefix without splitting a grapheme.
/// The caller updates only its plaintext copy; this never writes storage.
pub(super) fn stored_wallet_name(name: &str) -> Option<&str> {
    if !valid_contents(name) {
        return None;
    }
    let end = name
        .grapheme_indices(true)
        .nth(WALLET_NAME_MAX_CHARS)
        .map_or(name.len(), |(byte, _)| byte);
    Some(name[..end].trim_end())
}

fn valid_contents(name: &str) -> bool {
    name.len() <= WALLET_NAME_MAX_BYTES
        && name.trim() == name
        && unicode_normalization::is_nfc(name)
        && !name.chars().any(hidden)
}

fn hidden(c: char) -> bool {
    let v = u32::from(c);
    c.is_control()
        || (c != '\u{200D}' && FORMAT.iter().any(|&(lo, hi)| (lo..=hi).contains(&v)))
        || RESERVED_IGNORABLE
            .iter()
            .any(|&(lo, hi)| (lo..=hi).contains(&v))
        || matches!(c, '\u{2028}' | '\u{2029}')
        || matches!(v, 0xE000..=0xF8FF | 0xF_0000..=0xF_FFFD | 0x10_0000..=0x10_FFFD)
        || matches!(v, 0xFDD0..=0xFDEF)
        || v & 0xFFFE == 0xFFFE
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn shared_grapheme_and_byte_boundary_vectors() {
        let fixture: serde_json::Value = serde_json::from_str(include_str!(
            "../../../../fixtures/app/vault_name_policy_v1.json"
        ))
        .unwrap();
        assert_eq!(fixture["unicode_version"], "16.0.0");
        assert_eq!(unicode_segmentation::UNICODE_VERSION, (16, 0, 0));
        for vector in fixture["vectors"].as_array().unwrap() {
            let input = vector["input"].as_str().unwrap();
            assert_eq!(input.len(), vector["utf8_bytes"].as_u64().unwrap() as usize);
            assert_eq!(
                input.graphemes(true).count(),
                vector["graphemes"].as_u64().unwrap() as usize,
                "{}",
                vector["id"]
            );
            assert_eq!(
                is_valid_wallet_name(input),
                vector["rust_valid"].as_bool().unwrap(),
                "{}",
                vector["id"]
            );
            assert_eq!(
                stored_wallet_name(input),
                vector["stored_rust_label"].as_str(),
                "{}",
                vector["id"]
            );
        }
    }

    #[test]
    fn accepts_emoji_marks_and_complex_scripts_on_every_platform() {
        for name in [
            "",
            "Vault One",
            "\u{2764}\u{FE0F}",
            "\u{2764}\u{FE0E} text",
            "\u{1F600}",
            "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}",
            "\u{1F44D}\u{1F3FD}",
            "\u{1F1F0}\u{1F1F7}",
            "\u{0E2A}\u{0E27}\u{0E31}\u{0E2A}\u{0E14}\u{0E35}",
            "\u{0928}\u{092E}\u{0938}\u{094D}\u{0924}\u{0947}",
            "\u{D55C}\u{AE00} \u{C9C0}\u{AC11}",
            "caf\u{00E9}",
            &"a".repeat(WALLET_NAME_MAX_CHARS),
            &"\u{AC00}".repeat(WALLET_NAME_MAX_CHARS),
        ] {
            assert!(is_valid_wallet_name(name), "{name:?}");
        }
    }

    #[test]
    fn rejects_hidden_unnormalized_padded_and_overlong_names() {
        for name in [
            " padded",
            "padded ",
            "\u{3000}",
            "line\nbreak",
            "tab\tname",
            "nul\u{0}",
            "del\u{7F}",
            "c1\u{85}",
            "left\u{202E}right",
            "mark\u{200E}",
            "zero\u{200B}width",
            "soft\u{00AD}hyphen",
            "bom\u{FEFF}",
            "tag\u{E0041}",
            "line\u{2028}sep",
            "para\u{2029}sep",
            "private\u{E000}",
            "plane\u{F0000}",
            "non\u{FDD0}char",
            "non\u{FFFE}char",
            "reserved\u{2065}",
            "reserved\u{E0080}",
            "e\u{0301}",
            &"a".repeat(WALLET_NAME_MAX_CHARS + 1),
            &"\u{AC00}".repeat(WALLET_NAME_MAX_BYTES / 3 + 1),
            &"\u{1F600}".repeat(WALLET_NAME_MAX_BYTES / 4 + 1),
        ] {
            assert!(!is_valid_wallet_name(name), "{name:?}");
        }
    }
}
