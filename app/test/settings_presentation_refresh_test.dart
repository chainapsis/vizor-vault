import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/setup_metadata_service.dart';
import 'package:vault/data/signer_network.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/vault_controller.dart';

import 'support/account_avatar_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';

final class _Names implements AccountDisplayNameStore {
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

final class _Metadata implements SetupMetadataService {
  Future<VaultSetupMetadata?> Function() read = () async => null;
  @override
  Future<VaultSetupMetadata?> load() => read();
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.chainapsis.seal/native');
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
          expect(app.accountNameAvailable, isFalse);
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
