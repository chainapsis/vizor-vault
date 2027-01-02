//! The native address result uses the discriminants of vizor-vault-core, not list indices.
use super::{HEADER, lower_first};
use vizor_vault_core::address_check::{
    AddressKind, AddressNetwork, AddressVerdict, ComponentState, OrchardKeys,
};

struct Labels {
    name: &'static str,
    values: Vec<(u32, String, String)>,
}

// Require an explicit channel spelling for every variant and derive Dart names
// from those same variants. Address kind abbreviations are case-sensitive.
macro_rules! labels {
    ($ty:ident, $name:literal, $($variant:ident $(=> $label:literal)?),+ $(,)?) => {{
        let values = [$($ty::$variant),+].into_iter().map(|value| {
            let dart = lower_first(&format!("{value:?}"));
            let wire = match value {
                $($ty::$variant => labels!(@wire dart $(, $label)?)),+
            };
            (value as u32, dart, wire)
        }).collect();
        Labels { name: $name, values }
    }};
    (@wire $dart:ident) => { $dart.clone() };
    (@wire $dart:ident, $label:literal) => { $label.to_owned() };
}

fn tables() -> [Labels; 5] {
    [
        labels!(
            AddressVerdict,
            "AddressVerdict",
            OwnedReceive,
            OwnedChange,
            OwnedMixed,
            Foreign,
            Inconclusive,
            Partial,
            MixedMismatch,
            Unsupported,
            WrongNetwork,
            UnavailableNetwork
        ),
        labels!(AddressKind, "AddressKind", Ua => "UA", P2pkh => "P2PKH", P2sh => "P2SH",
            Tex => "TEX", Sapling => "Sapling", Sprout => "Sprout"),
        labels!(AddressNetwork, "AddressNetwork", Mainnet, Testnet, Regtest),
        labels!(
            ComponentState,
            "AddressComponentState",
            Absent,
            OwnedReceive,
            OwnedChange,
            Foreign,
            NotFoundInWindow,
            NotChecked
        ),
        labels!(OrchardKeys, "AddressOrchardKeys", Absent, Legacy, Switched),
    ]
}

pub(super) fn kotlin(out: &mut String) {
    for table in tables() {
        out.push_str(&format!(
            "internal val {}Labels = mapOf(\n",
            lower_first(table.name)
        ));
        for (code, _, label) in table.values {
            out.push_str(&format!("    {code} to \"{label}\",\n"));
        }
        out.push_str(")\n\n");
    }
}

pub(super) fn swift(out: &mut String) {
    for table in tables() {
        out.push_str(&format!(
            "\n  static let {}Labels: [UInt32: String] = [\n",
            lower_first(table.name)
        ));
        for (code, _, label) in table.values {
            out.push_str(&format!("    {code}: \"{label}\",\n"));
        }
        out.push_str("  ]\n");
    }
}

pub(super) fn dart() -> String {
    let mut out = format!("{HEADER}\npart of 'address_check_client.dart';\n");
    for table in tables() {
        let name = table.name;
        let variants = table
            .values
            .iter()
            .map(|(_, variant, _)| variant.as_str())
            .collect::<Vec<_>>();
        let compact = format!("enum {name} {{ {} }}", variants.join(", "));
        if compact.len() <= 80 {
            out.push_str(&format!("\n{compact}\n"));
        } else {
            out.push_str(&format!("\nenum {name} {{\n"));
            for variant in variants {
                out.push_str(&format!("  {variant},\n"));
            }
            out.push_str("}\n");
        }
        if name == "AddressKind" {
            out.push_str("\nconst _addressKinds = <String, AddressKind>{\n");
            for (_, variant, wire) in table.values {
                out.push_str(&format!("  '{wire}': AddressKind.{variant},\n"));
            }
            out.push_str("};\n");
        }
    }
    out
}
