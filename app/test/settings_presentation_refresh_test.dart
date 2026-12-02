import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/features/wallet/native/account_avatar_client.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/settings/native/qr_auto_close_client.dart';
import 'package:vizor_vault/core/wallet/setup_metadata_client.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/app/vault_controller.dart';

import 'support/account_avatar_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/vault_semantic_finders.dart';
import 'support/design_capture.dart' show precacheVisibleImages;

final class _Names implements AccountDisplayNameClient {
  bool fail = false;
  @override
  Future<AccountDisplayName?> load() async {
    if (fail) throw StateError('Public synthetic read failure');
    return AccountDisplayName.fromLocalInput('Travel');
  }

  @override
  Future<void> save(AccountDisplayName name) async {}
  @override
  Future<void> clear() async {}
}

final class _Metadata implements SetupMetadataClient {
  Future<VaultSetupMetadata?> Function() read = () async => null;
  @override
  Future<VaultSetupMetadata?> load() => read();
}

final class _HeldQr implements QrAutoCloseClient {
  final reply = Completer<QrAutoCloseResult>();
  static const current = QrAutoClosePreference(
    enabled: true,
    revision: 1,
    retryRequired: false,
  );
  @override
  Future<QrAutoClosePreference> read() async => current;
  @override
  Future<QrAutoCloseResult> set(
    String id, {
    required bool enabled,
    required int expectedRevision,
  }) => reply.future;
  @override
  Future<void> cancel(String id) async {}
}

void main() {
  WalletSelectionController.observe('0100000000000000');
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  testWidgets('QR switch pending keeps paint and real admission', (
    tester,
  ) async {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view.physicalSize = const Size(400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final epoch = signerNetworkState.epoch + 1;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'networkState') {
        return {'version': 1, 'network': 1, 'epoch': epoch};
      }
      if (call.method == 'walletSelectionSession') {
        return {'version': 1, 'session': '0100000000000000'};
      }
      if (call.method == 'appVersion') {
        return {
          'version': 1,
          'name': 'host test',
          'build': 'f2d',
          'supportedNetworkUpgrade': 'public upgrade',
        };
      }
      throw MissingPluginException(call.method);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await verifyNativeSignerNetwork();
    final signer = VaultController(CustodyObservationNative());
    final qr = _HeldQr();
    final app = AppController(
      signer,
      vaultService: MemoryVaultService(
        state: VaultState.locked,
        profile: RecoveryProfile.iosKeychain.wireId,
      ),
      passphraseService: PassphraseFake(),
      qrAutoCloseService: qr,
      accountDisplayNameStore: _Names(),
      accountAvatarStore: MemoryAvatarStore()..stored = AccountAvatar.profile01,
      setupMetadataService: _Metadata(),
    );
    addTearDown(() {
      app.dispose();
      signer.dispose();
    });
    await app.refreshInventory();
    await app.qrAutoClose.load();
    await app.refreshAccountAvatar();
    app.selectSection(AppSection.settings);
    final theme = buildAppTheme(Brightness.light)
        .copyWith(platform: TargetPlatform.iOS);
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: ProductShell(controller: app),
      ),
    );
    await tester.pumpAndSettle();
    await precacheVisibleImages(tester);
    await tester.pumpAndSettle();
    final tile = vaultControl(VaultSemanticIds.settingsQrAutoClose);
    final other = vaultControl(VaultSemanticIds.settingsProtection);
    await tester.ensureVisible(tile);
    await tester.pumpAndSettle();
    expect(tile.hitTestable(), findsOneWidget);

    SemanticsProperties properties(Finder finder) =>
        tester.widget<Semantics>(finder).properties;
    final before = properties(tile);
    final geometry = tester.getRect(tile);
    final otherGeometry = tester.getRect(other);
    expect(before.enabled, isTrue);
    await tester.tap(tile);
    await tester.pump();
    expect(app.busy, isTrue);
    final pending = properties(tile);
    expect(pending.enabled, isFalse);
    expect(pending.onTap, isNull);
    expect(pending.selected, before.selected);
    expect(pending.toggled, before.toggled);
    expect(tester.getRect(tile), geometry);
    expect(tester.getRect(other), otherGeometry);

    final rendered = find.descendant(of: tile, matching: find.byType(Switch));
    expect(tester.widget<Switch>(rendered).value, before.toggled);
    expect(tester.widget<Switch>(rendered).onChanged, isNull);
    qr.reply.complete(
      const QrAutoCloseResult(_HeldQr.current, QrAutoCloseOutcome.cancelled),
    );
    await tester.pumpAndSettle();
    final cancelled = properties(tile);
    expect(cancelled.enabled, isTrue);
    expect(cancelled.selected, before.selected);
    expect(cancelled.toggled, before.toggled);
    expect(app.busy, isFalse);
    expect(tester.getRect(tile), geometry);
    expect(tester.getRect(other), otherGeometry);
  });

  for (final failedName in [false, true]) {
    testWidgets(
      'presentation waits for metadata after name ${failedName ? 'failure' : 'success'}',
      (tester) async {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'networkState') {
            return {
              'version': 1,
              'network': 1,
              'epoch': signerNetworkState.epoch + 1,
            };
          }
          throw MissingPluginException(call.method);
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        await verifyNativeSignerNetwork();
        final signer = VaultController(CustodyObservationNative());
        final names = _Names();
        final metadata = _Metadata();
        final app = AppController(
          signer,
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: RecoveryProfile.androidStrongBox.wireId,
          ),
          passphraseService: PassphraseFake(),
          accountDisplayNameStore: names,
          accountAvatarStore: MemoryAvatarStore(),
          setupMetadataService: metadata,
          initialStage: AppStage.shell,
        );
        addTearDown(() {
          app.dispose();
          signer.dispose();
        });
        await app.refreshInventory();
        expect(app.accountPresentationRefreshing, isFalse);
        names.fail = failedName;
        final pending = Completer<VaultSetupMetadata?>();
        metadata.read = () => pending.future;
        final refresh = app.refreshInventory();
        for (var frame = 0; frame < 4; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(app.accountNames.busy, isFalse);
          expect(app.accountPresentationRefreshing, isTrue);
          expect(
            app.accountNameAvailable,
            isTrue,
            reason: 'same-wallet reread retains the previously confirmed name',
          );
          expect(app.accountDisplayName.customLabel, 'Travel');
        }
        pending.complete(null);
        await refresh;
        expect(app.accountPresentationRefreshing, isFalse);
        expect(app.accountNameAvailable, !failedName);
      },
    );
  }

  for (final interruption in ['background', 'exit']) {
    testWidgets('an older refresh is fenced after $interruption', (
      tester,
    ) async {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var network = 1;
      var nativeEpoch = signerNetworkState.epoch + 1;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'networkState') {
          return {'version': 1, 'network': network, 'epoch': nativeEpoch};
        }
        if (call.method == 'walletSelectionSession') {
          return {'version': 1, 'session': '0100000000000000'};
        }
        if (call.method == 'networkSwitch') {
          network = 2;
          return {'version': 1, 'network': network, 'epoch': ++nativeEpoch};
        }
        throw MissingPluginException(call.method);
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await verifyNativeSignerNetwork();
      final signer = VaultController(CustodyObservationNative());
      final metadata = _Metadata();
      final app = AppController(
        signer,
        vaultService: MemoryVaultService(
          state: VaultState.locked,
          profile: RecoveryProfile.androidStrongBox.wireId,
        ),
        passphraseService: PassphraseFake(),
        accountDisplayNameStore: _Names(),
        accountAvatarStore: MemoryAvatarStore(),
        setupMetadataService: metadata,
        initialStage: AppStage.shell,
      );
      addTearDown(() {
        app.dispose();
        signer.dispose();
      });
      await app.refreshInventory();
      final old = Completer<VaultSetupMetadata?>();
      metadata.read = () => old.future;
      final oldRefresh = app.switchNetwork(true);
      await tester.pump(const Duration(milliseconds: 16));
      expect(app.accountPresentationRefreshing, isTrue);
      if (interruption == 'exit') {
        app.openRecoveryGuide();
        expect(app.stage, AppStage.recoveryGuide);
        expect(app.accountPresentationRefreshing, isFalse);
        old.complete(null);
        await oldRefresh;
        expect(app.stage, AppStage.recoveryGuide);
        expect(app.accountNameAvailable, isFalse);
        expect(app.accountPresentationRefreshing, isFalse);
        return;
      }
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      app.onLifecycle(AppLifecycleState.paused);
      expect(app.accountPresentationRefreshing, isFalse);
      final successor = Completer<VaultSetupMetadata?>();
      metadata.read = () => successor.future;
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      app.onLifecycle(AppLifecycleState.resumed);
      await tester.pump(const Duration(milliseconds: 16));
      final nextRefresh = app.refreshInventory();
      await tester.pump(const Duration(milliseconds: 16));
      expect(app.accountPresentationRefreshing, isTrue);
      old.complete(null);
      await oldRefresh;
      await tester.pump(const Duration(milliseconds: 16));
      expect(app.accountPresentationRefreshing, isTrue);
      expect(app.accountNameAvailable, isFalse);
      successor.complete(null);
      await nextRefresh;
      await tester.pump(const Duration(milliseconds: 16));
      expect(app.accountPresentationRefreshing, isFalse);
      expect(app.accountNameAvailable, isTrue);
    });
  }
}
