import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/native_service.dart';
import 'package:seal/data/vault_service.dart';
import 'package:seal/ui/app_controller.dart';
import 'package:seal/ui/seal_controller.dart';

import 'support/custody_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final profile in [
    'android-strongbox',
    'android-tee',
    'ios-keychain-user-presence',
  ]) {
    group(profile, () {
      late SealController signer;
      late MemoryVaultService vault;
      late AppController app;
      setUp(() {
        signer = SealController(CustodyObservationNative());
        vault = MemoryVaultService(state: VaultState.locked, profile: profile);
        app = AppController(signer, vaultService: vault);
      });
      tearDown(() {
        app.dispose();
        signer.dispose();
      });

      test('Home waits for the automatic OS entry result', () async {
        final result = Completer<VaultInventory>();
        vault.onInspect = () => result.future;
        final launch = app.refreshInventory();
        await Future<void>.delayed(Duration.zero);
        expect(vault.inspections, 1);
        expect(vault.authenticatedInspections, 1);
        expect(app.hasLockedVault, isFalse);
        expect(app.stage, AppStage.storageBlocked);
        expect(app.storageProblem.title, 'Vault locked');
        expect(app.busy, isTrue);
        result.complete(
          VaultInventory.fromNative({
            'version': 1,
            'state': 'locked',
            'profile': profile,
          }),
        );
        await launch;
        expect(app.stage, AppStage.shell);
        expect(app.hasLockedVault, isTrue);
      });

      test('denial cannot reuse the public locked observation', () async {
        vault.onInspect = () =>
            Future.error(const NativeFailure('vault_cancelled'));
        await app.refreshInventory();
        expect(app.stage, AppStage.storageBlocked);
        expect(app.hasLockedVault, isFalse);
        expect(app.requiresInventoryAuthentication, isTrue);
        app.openRequestReview();
        expect(app.stage, AppStage.storageBlocked);
        expect(vault.authenticatedInspections, 1);
        await Future<void>.delayed(Duration.zero);
        expect(vault.authenticatedInspections, 1);
        vault.onInspect = null;
        await app.inspectStorage();
        expect(app.stage, AppStage.shell);
        expect(vault.authenticatedInspections, 2);
      });

      test(
        'same-foreground navigation reuses only public UI admission',
        () async {
          await app.refreshInventory();
          app.openRecoveryGuide();
          await app.closeRecoveryGuide();
          expect(app.stage, AppStage.shell);
          expect(vault.inspections, 1);
          expect(vault.authenticatedInspections, 1);
        },
      );

      test('unavailable authentication offers a safe retry', () async {
        vault.onInspect = () =>
            Future.error(const NativeFailure('vault_unavailable'));
        await app.refreshInventory();
        expect(app.hasLockedVault, isFalse);
        expect(app.requiresInventoryAuthentication, isTrue);
        expect(app.storageProblem.title, "Can't unlock vault");
        expect(app.storageProblem.description, contains('device passcode'));
        expect(
          app.storageProblem.description,
          isNot(contains('inspection code')),
        );
        vault.onInspect = null;
        await app.inspectStorage();
        expect(app.hasLockedVault, isTrue);
        expect(vault.authenticatedInspections, 2);
      });

      test(
        'native storage failure retains storage recovery guidance',
        () async {
          vault.onInspect = () =>
              Future.error(const NativeFailure('vault_storage'));
          await app.refreshInventory();
          expect(app.hasLockedVault, isFalse);
          expect(app.storageProblem.title, 'Storage could not be checked');
          expect(app.storageProblem.description, contains('APP-I03'));
        },
      );

      test('actual background covers Home and requires fresh entry', () async {
        await app.refreshInventory();
        app.onLifecycle(AppLifecycleState.paused);
        expect(app.stage, AppStage.loading);
        expect(app.hasLockedVault, isFalse);
        vault.onInspect = () =>
            Future.error(const NativeFailure('vault_denied'));
        app.onLifecycle(AppLifecycleState.resumed);
        await Future<void>.delayed(Duration.zero);
        expect(app.stage, AppStage.storageBlocked);
        expect(app.hasLockedVault, isFalse);
        expect(vault.authenticatedInspections, 2);
        expect(vault.inspections, 2);
      });

      test('unhealthy inventory never prompts or opens Home', () async {
        for (final state in [
          VaultState.missing,
          VaultState.corrupt,
          VaultState.inconsistent,
        ]) {
          vault.state = state;
          vault.profile = null;
          await app.refreshInventory();
          expect(app.stage, AppStage.storageBlocked);
          expect(app.hasLockedVault, isFalse);
        }
        expect(vault.authenticatedInspections, 0);
      });
    });
  }
}
