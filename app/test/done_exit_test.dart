import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/features/account/screens/account_screen.dart';
import 'package:vizor_vault/features/account/screens/connect_wallet_screen.dart';
import 'package:vizor_vault/features/account/screens/receive_address_screen.dart';
import 'package:vizor_vault/features/address_check/screens/address_screen.dart';
import 'package:vizor_vault/features/home/screens/home_content.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/account_avatar_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';

import 'account_service_test.dart' show fixture;
import 'support/receive_address_fixture.dart';
import 'support/account_avatar_fakes.dart';
import 'support/account_name_fakes.dart' show EditorStore;
import 'support/address_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/request_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/unified_scan_fakes.dart';
import 'support/vault_semantic_finders.dart';

AccountDisplay _address() => AccountDisplay.fromReceiveAddress({
  'ok': true,
  'kind': 'receiveAddress',
  'quantumSafe': quantumSafeHalfFixture(),
  'network': kSignerNetwork,
  'address': '${kSignerNetwork == 'mainnet' ? 'u1' : 'utest1'}${'q' * 76}',
  'frame': {'size': 21, 'modules': '1' * (21 * 21)},
});

/// Every screen the shell can show around a private page, by name.
final _pages = <String, Finder>{
  'home': find.byType(HomeContent),
  'settings': find.byType(SettingsScreen),
  'connect': find.byType(ConnectWalletPage),
  'account QR': find.byType(AccountScreen),
  'my address': find.byType(ReceiveAddressScreen),
  'address result': find.byType(AddressScreen),
};

Set<String> _shown() => {
  for (final MapEntry(:key, :value) in _pages.entries)
    if (value.evaluate().isNotEmpty) key,
};

class _Rig {
  _Rig() {
    account.onReveal = () async => AccountDisplay.fromNative(fixture());
    account.onReceiveAddressReveal = () async => _address();
    app = AppController(
      signer,
      passphraseService: PassphraseFake()..sessions = vault.sessions,
      accountDisplayNameStore: EditorStore()
        ..stored = AccountDisplayName.fromLocalInput('Main'),
      accountAvatarStore: MemoryAvatarStore()..stored = AccountAvatar.profile06,
      vaultService: vault,
      accountService: account,
      sharedSpendService: RecordingSharedSpendService(),
      addressService: address,
      addressCameraService: RequestCamera(),
      unifiedScanService: unified,
      unifiedCameraService: RequestCamera(),
      waitForHiddenFrame: () => WidgetsBinding.instance.endOfFrame,
    );
  }
  final signer = VaultController(CustodyObservationNative());
  final vault = MemoryVaultService(
    state: VaultState.locked,
    profile: RecoveryProfile.androidStrongBox.wireId,
  );
  final account = RecordingAccountService();
  final address = RecordingAddressService();
  final unified = RecordingUnifiedScanService(selectionKind: 'address');
  late final AppController app;
}

const _channel = MethodChannel('com.keplr.vizor.vault/native');

Future<_Rig> _mount(WidgetTester tester) async {
  tester.view.physicalSize = const Size(375, 812);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_channel, (call) async {
    final begin = call.method == 'beginQrPresentation';
    if (!begin && call.method != 'endQrPresentation') return null;
    return {
      'version': 1,
      'id': (call.arguments as Map)['id'],
      'status': begin ? 'active' : 'ended',
    };
  });
  final rig = _Rig();
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    messenger.setMockMethodCallHandler(_channel, null);
    rig.app.dispose();
    rig.signer.dispose();
    await rig.account.privacy.close();
    await rig.address.privacy.close();
    await rig.unified.dispose();
  });
  await rig.app.refreshInventory();
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(Brightness.light),
      home: ProductShell(
        controller: rig.app,
        cameraBuilder: (_, _) => const Text('Injected camera'),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return rig;
}

Future<void> _revealAccountQr(WidgetTester tester, _Rig rig) async {
  rig.app.openAccountReveal();
  await tester.pumpAndSettle();
  expect(_shown(), contains('connect'));
  await tester.tap(vaultControl(VaultSemanticIds.accountExportShieldedOnly));
  await tester.pumpAndSettle();
  await tester.tap(vaultControl(VaultSemanticIds.accountExportApprove));
  await tester.pumpAndSettle();
  expect(_shown(), {'account QR'});
}

/// Holds native cleanup open, leaves with [leave], and checks that [origin] is
/// the only page shown from the next frame until well after cleanup ends.
Future<void> _expectOneStep(
  WidgetTester tester,
  _Rig rig, {
  required Completer<void> cleanup,
  required Future<void> Function() leave,
  required String origin,
}) async {
  await leave();
  Element? page;
  for (var frame = 0; frame < 24; frame++) {
    await tester.pump(const Duration(milliseconds: 16));
    expect(_shown(), {origin}, reason: 'frame $frame, cleanup open');
    page ??= tester.element(_pages[origin]!);
  }
  // The stage waits for native cleanup, so nothing new can start yet.
  expect(rig.app.stage, isNot(AppStage.shell));
  expect(rig.app.busy, isTrue);
  expect(rig.app.canOpenAccountReveal, isFalse);
  cleanup.complete();
  for (var frame = 0; frame < 24; frame++) {
    await tester.pump(const Duration(milliseconds: 16));
    expect(_shown(), {origin}, reason: 'frame $frame, cleanup done');
  }
  expect(rig.app.stage, AppStage.shell);
  expect(tester.element(_pages[origin]!), same(page));
  expect(tester.takeException(), isNull);
}

void main() {
  for (final origin in ['home', 'settings']) {
    testWidgets('Done on the account QR returns to $origin in one step', (
      tester,
    ) async {
      final rig = await _mount(tester);
      if (origin == 'settings') {
        rig.app.selectSection(AppSection.settings);
        await tester.pumpAndSettle();
      }
      final before = _shown();
      await _revealAccountQr(tester, rig);
      final cleanup = Completer<void>();
      rig.account.onCancel = () => cleanup.future;
      // Home stays mounted behind Settings, so compare with the start.
      await tester.tap(vaultControl(VaultSemanticIds.accountExportHide));
      for (var frame = 0; frame < 24; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(_shown(), before, reason: 'frame $frame, cleanup open');
      }
      expect(rig.app.stage, AppStage.accountReveal);
      expect(rig.app.busy, isTrue);
      expect(rig.app.canOpenAccountReveal, isFalse);
      cleanup.complete();
      await tester.pumpAndSettle();
      expect(_shown(), before);
      expect(rig.app.stage, AppStage.shell);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Done on My address returns Home in one step', (tester) async {
    final rig = await _mount(tester);
    rig.app.openReceiveAddress();
    await tester.pumpAndSettle();
    expect(_shown(), {'my address'});
    final cleanup = Completer<void>();
    rig.account.onCancel = () => cleanup.future;
    await _expectOneStep(
      tester,
      rig,
      cleanup: cleanup,
      leave: () => tester.tap(find.text(ScreenCopy.done)),
      origin: 'home',
    );
  });

  testWidgets('Done on an address result returns Home in one step', (
    tester,
  ) async {
    final rig = await _mount(tester);
    unawaited(rig.app.openUnifiedScan());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 801));
    await tester.pump();
    rig.unified.emitCandidate();
    await tester.pumpAndSettle();
    expect(_shown(), {'address result'});
    final cleanup = Completer<void>();
    rig.address.onAcknowledge = (_) => cleanup.future;
    await _expectOneStep(
      tester,
      rig,
      cleanup: cleanup,
      leave: () => tester.tap(find.text(ScreenCopy.done)),
      origin: 'home',
    );
  });

  testWidgets('a refused account reveal stays on Connect Vizor Wallet', (
    tester,
  ) async {
    final rig = await _mount(tester);
    rig.account.onReveal = null;
    rig.app.openAccountReveal();
    await tester.pumpAndSettle();
    await tester.tap(vaultControl(VaultSemanticIds.accountExportShieldedOnly));
    await tester.pumpAndSettle();
    final cleanup = Completer<void>();
    rig.account.onCancel = () => cleanup.future;
    await tester.tap(vaultControl(VaultSemanticIds.accountExportApprove));
    for (var frame = 0; frame < 12; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(_shown(), containsAll(['connect', 'account QR']));
    }
    cleanup.complete();
    await tester.pumpAndSettle();
    expect(_shown(), containsAll(['connect', 'account QR']));
    expect(rig.app.stage, AppStage.accountReveal);
  });

  testWidgets('the iOS edge still goes back beside the address swipe', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      final rig = await _mount(tester);
      rig.app.openReceiveAddress();
      await tester.pumpAndSettle();
      final qr = tester.getCenter(
        vaultControl(VaultSemanticIds.receiveAddressQr),
      );
      await tester.flingFrom(qr, const Offset(-200, 0), 1000);
      await tester.pumpAndSettle();
      expect(rig.app.receiveQuantumSafe, isTrue);
      expect(_shown(), {'my address'});
      // From the edge the same rightward drag leaves instead of paging back.
      await tester.flingFrom(Offset(4, qr.dy), const Offset(200, 0), 1000);
      await tester.pumpAndSettle();
      expect(_shown(), {'home'});
      expect(rig.app.stage, AppStage.shell);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
