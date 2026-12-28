#!/usr/bin/env python3
"""Source guard for the device-private QR persona boundary; python3 -I only.

These checks constrain wiring/storage/FFI shape. They are not a proof of
platform secrecy or of every possible future persistence path.
"""
from pathlib import Path
import unittest

ROOT=Path(__file__).resolve().parents[1]


def production(path):
    return (ROOT/path).read_text().split('#[cfg(test)]\nmod tests')[0]


def scanned(paths):
    """The checked targets; a scan that finds none must fail, not pass vacuously."""
    paths=list(paths)
    if not paths:
        raise AssertionError('source scan matched no files')
    return paths


class NameBoundary(unittest.TestCase):
    def test_account_name_reference_matches_the_wire_key(self):
        protocol = ROOT / 'crates/vizor-vault-protocol/PROTOCOL.md'
        _, _, section = protocol.read_text().partition('### Account')
        schema = section.partition('\n#')[0]
        self.assertRegex(schema, r'(?m)^\| 21 \| text \| account name\b')

        codec = production('crates/vizor-vault-protocol/src/protobuf/body.rs')
        self.assertRegex(codec, r'\.display_name\s*\{\s*w\.bytes\(21, name\.as_bytes\(\)\)')

        architecture = ' '.join((ROOT / 'docs/ARCHITECTURE.md').read_text().split())
        self.assertIn(
            'Vault includes the [account name (key 21)]'
            '(../crates/vizor-vault-protocol/PROTOCOL.md#account) in every account QR',
            architecture,
        )

    def test_persona_derivation_has_no_persistence_or_extra_entropy_read(self):
        source=production('crates/vizor-vault-store/src/multi_wallet/name.rs')
        for token in ('std::fs', 'write_all', 'serde', 'getrandom', 'from_protected', 'derive_seed', 'persist', 'println!', 'dbg!'):
            self.assertNotIn(token,source)
        store=production('crates/vizor-vault-store/src/multi_wallet/mod.rs')
        self.assertIn('bytes[173..].iter().any(|b| *b != 0)',store)
        self.assertNotIn('NAME_USER_SET_OFFSET',store)
        owner=production('crates/vizor-vault-mobile/src/viewing_api.rs')
        context=owner.split('struct ActiveHiddenContext {',1)[1].split('\n}',1)[0]
        self.assertNotIn('name',context)

    def test_keys_and_hmac_are_private_and_only_a_string_can_leave_store(self):
        source=production('crates/vizor-vault-store/src/multi_wallet/name.rs')
        self.assertRegex(source,r'\nfn hmac_sha256\(key: &\[u8; 32\]')
        self.assertNotRegex(source,r'pub[^\n]*hmac_sha256')
        for value in ('ipad','opad','digest','name_key','message','block'):
            self.assertRegex(source,r'let mut '+value+r' = Zeroizing::new')
        store=production('crates/vizor-vault-store/src/multi_wallet/mod.rs')
        self.assertRegex(store,r'pub fn derived_account_qr_name\([\s\S]*?&self,[\s\S]*?\) -> Result<String, MultiWalletError>')
        app=scanned(path for path in (ROOT/'app').rglob('*') if path.suffix in {'.dart','.swift','.kt','.h'})
        self.assertTrue({'.dart','.swift','.kt','.h'} <= {path.suffix for path in app})
        for path in app:
            text=path.read_text()
            self.assertFalse(any(t in text for t in ('NAME_KEY_DOMAIN','derived_account_qr_name','name_key')),str(path))

    def test_derived_paint_stays_in_the_live_context_projection(self):
        # Retained Home names are checked by behaviour in
        # app/test/wallet_display_owner_test.dart, not by source shape.
        controller='\n'.join(p.read_text() for p in (ROOT/'app/lib/app').glob('app_*.dart'))
        owner=(ROOT/'app/lib/features/wallet/state/wallet_display_owner.dart').read_text()
        discard=owner.split('void discardIdentity() {',1)[1].split('\n  }',1)[0]
        self.assertIn('_displayIdentity = null;',discard)
        events=(ROOT/'app/lib/app/app_session.dart').read_text()
        session=events.split('void _onNativeSessionState(SessionState state) {',1)[1].split('\n  }',1)[0]
        changed_context=session.split('if (previous != null && previous.context != state.context) {',1)[1].split('\n    }',1)[0]
        self.assertIn('displayOwner.discardIdentity();',changed_context)
        self.assertNotIn("? 'Wallet' : 'Vault $selectedWalletNumber'",controller)
        settings=(ROOT/'app/lib/features/settings/screens/settings_screen.dart').read_text()
        self.assertIn('_networkProfile = controller.accountNames.value.isDefault',settings)
        dart=(ROOT/'app/lib/core/wallet/wallet_display_identity.dart').read_text()
        self.assertIn("final name = value?['name'];",dart)
        self.assertNotIn('save(',dart)
        self.assertNotIn('log(',dart)
        ios = ROOT/'app/ios/Runner'
        self.assertIn('IOSWalletPresentationMethod(rawValue: call.method)', (ios/'NativeBridge+Purpose.swift').read_text())
        swift = (ios/'WalletPresentationChannel.swift').read_text()
        projection = swift.split('case .selectedWalletDisplayIdentity:', 1)[1].split('case .selectedWalletSummary:', 1)[0]
        self.assertIn('store.selectedDisplayIdentity(', projection)
        self.assertIn('"name": display.name', projection)
        android = ROOT/'app/android/app/src/main/kotlin/com/keplr/vizor/vault'
        self.assertIn('walletPresentation.handleSelection(call, result)', (android/'MainActivity.kt').read_text())
        channel = (android/'WalletPresentationChannel.kt').read_text()
        identity = channel.split('"selectedWalletDisplayIdentity" ->', 1)[1].split('"selectedWalletSummary" ->', 1)[0]
        self.assertIn('WalletPresentation.selectedDisplayIdentity(', identity)
        self.assertIn('"name" to name', identity)

    def test_native_origin_selects_stored_base_before_any_prf_call(self):
        source=production('crates/vizor-vault-mobile/src/viewing_api.rs')
        body=source.split('fn account_name_for_origin(',1)[1].split('\npub(super) fn selected_origin',1)[0]
        self.assertIn('if origin == SelectedOrigin::Base',body)
        self.assertIn('let Some(name) = wallet.account_qr_name()',body)
        self.assertLess(body.index('return Ok'),body.index('derived_account_qr_name'))
        self.assertIn('seed_fingerprint()',body)
        self.assertNotIn('account_commitment.as_bytes()',body)
        for path in ('crates/vizor-vault-mobile/src/export_api.rs','crates/vizor-vault-mobile/src/pq_transparent_api.rs'):
            self.assertIn('.account_export()?',(ROOT/path).read_text())


class ScanGuard(unittest.TestCase):
    def test_a_scan_with_no_targets_fails(self):
        with self.assertRaises(AssertionError):
            scanned(path for path in (ROOT/'app').rglob('*') if path.suffix == '.no-such-source')


if __name__=='__main__':unittest.main(verbosity=2)
