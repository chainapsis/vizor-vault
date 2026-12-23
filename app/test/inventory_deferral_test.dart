import 'package:vizor_vault/core/copy/model_copy.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';

import 'support/address_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/request_fakes.dart';
import 'support/shared_spend_fixture_service.dart';

Future<void> _settle() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

final class _Rig {
  _Rig() {
    request.installChannel();
    app = AppController(
      signer,
      vaultService: vault,

      accountService: account,
      passphraseService: PassphraseFake(sessions: vault.sessions),
      addressService: address,
      sharedSpendService: request,
      requestCameraService: RequestCamera(),
    );
  }

  final signer = VaultController(CustodyObservationNative());
  final vault = MemoryVaultService(
    state: VaultState.locked,
    profile: 'android-strongbox',
  );
  final account = RecordingAccountService();
  final address = RecordingAddressService();
  final request = RecordingSharedSpendService();
  late final walletSelections = vault.sessions;
  var retirementEpoch = 0;
  late final AppController app;

  void retireWalletSelection() => walletSelections.retire(++retirementEpoch);

  Future<void> start() async {
    await app.refreshInventory();
    expect(app.stage, AppStage.shell);
    expect(vault.inspections, 1);
    expect(vault.authenticatedInspections, 1);
  }

  Future<void> dispose() async {
    app.dispose();
    signer.dispose();
    await account.privacy.close();
    await address.privacy.close();
    await request.dispose();
    await walletSelections.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Android first window focus', _firstFocusTests);
  group('after entry', _settledInventoryTests);
}

void _firstFocusTests() {
  late _Rig rig;

  setUp(() {
    rig = _Rig();
    rig.vault.onInventory = () async {
      rig.vault.onInventory = null;
      throw const NativeFailure('vault_inactive');
    };
  });

  tearDown(() => rig.dispose());

  Future<void> resume() async {
    rig.app.onLifecycle(AppLifecycleState.resumed);
    await _settle();
    expect(rig.vault.inspections, 1);
    expect(rig.app.stage, AppStage.loading);
  }

  test(
    'inactive public observation waits for release and reaches Welcome',
    () async {
      rig.vault
        ..state = VaultState.empty
        ..profile = null;
      await resume();
      rig.app.onAndroidPrivacyReleased();
      rig.app.onAndroidPrivacyReleased();
      await _settle();
      expect(rig.app.stage, AppStage.welcome);
      expect(rig.vault.inspections, 2);
      expect(rig.vault.authenticatedInspections, 0);
    },
  );

  test('release racing the refusal admits one normal locked entry', () async {
    final reply = Completer<VaultInventory>();
    rig.vault.onInventory = () => reply.future;
    await resume();
    rig.app.onAndroidPrivacyReleased();
    expect(rig.vault.inspections, 1);
    rig.vault.onInventory = null;
    reply.completeError(const NativeFailure('vault_inactive'));
    await _settle();
    rig.app.onAndroidPrivacyReleased();
    await _settle();
    expect(rig.app.stage, AppStage.shell);
    expect(rig.vault.inspections, 2);
    expect(rig.vault.authenticatedInspections, 1);
  });

  for (final code in ['vault_busy', 'vault_inactive']) {
    test('repeated releases cannot loop on $code', () async {
      rig.vault.onInventory = () async => throw NativeFailure(code);
      await resume();
      for (var i = 0; i < 3; i++) {
        rig.app.onAndroidPrivacyReleased();
        await _settle();
      }
      expect(rig.vault.inspections, code == 'vault_busy' ? 1 : 2);
      expect(rig.vault.authenticatedInspections, 0);
    });
  }

  test('release cannot replay an inactive authenticated inspection', () async {
    rig.vault.onInventory = null;
    rig.vault.onInspect = () async =>
        throw const NativeFailure('vault_inactive');
    await resume();
    rig.app.onAndroidPrivacyReleased();
    await _settle();
    expect(rig.vault.inspections, 1);
    expect(rig.vault.authenticatedInspections, 1);
  });

  test('pause leaves the next observation to real foreground', () async {
    await resume();
    rig.app.onLifecycle(AppLifecycleState.paused);
    rig.app.onAndroidPrivacyReleased();
    await _settle();
    expect(rig.vault.inspections, 1);
    rig.app.onLifecycle(AppLifecycleState.resumed);
    await _settle();
    expect(rig.vault.inspections, 2);
    expect(rig.vault.authenticatedInspections, 1);
  });

  test('unconfirmed lock blocks a late release', () async {
    await resume();
    rig.walletSelections.locking(failed: true);
    await _settle();
    rig.app.onAndroidPrivacyReleased();
    await _settle();
    expect(rig.vault.inspections, 1);
    expect(rig.vault.authenticatedInspections, 0);
  });
}

void _settledInventoryTests() {
  late _Rig rig;

  setUp(() async {
    rig = _Rig();
    await rig.start();
  });

  tearDown(() => rig.dispose());

  test(
    'refreshes around a queued inspection retain one authenticated read',
    () async {
      final inventory = rig.app.inventory!;
      final observation = Completer<VaultInventory>();
      final inspection = Completer<VaultInventory>();
      rig.vault.onInventory = () => observation.future;
      rig.vault.onInspect = () => inspection.future;

      final running = rig.app.refreshInventory();
      await _settle();
      await rig.app.refreshInventory();
      await rig.app.inspectStorage();
      await rig.app.refreshInventory();
      expect(rig.vault.inspections, 2);
      expect(rig.vault.authenticatedInspections, 1);

      observation.complete(inventory);
      await _settle();
      expect(rig.app.inventoryBusy, isTrue);
      expect(rig.vault.authenticatedInspections, 2);
      inspection.complete(inventory);
      await running;
      await _settle();

      expect(rig.vault.inspections, 2);
      expect(rig.vault.authenticatedInspections, 2);
      expect(rig.app.inventoryBusy, isFalse);
      expect(rig.app.stage, AppStage.shell);
    },
  );

  test(
    'a suspended observation retries once without replaying entry',
    () async {
      final inventory = rig.app.inventory!;
      final stale = Completer<VaultInventory>();
      final fresh = Completer<VaultInventory>();
      rig.vault.onInventory = () => stale.future;
      final running = rig.app.refreshInventory();
      await _settle();
      rig.app.setActive(false);
      rig.vault.onInventory = () => fresh.future;
      rig.app.setActive(true);
      rig.app.setActive(true);
      expect(rig.vault.inspections, 2);

      stale.complete(
        VaultInventory.fromNative({
          'version': 1,
          'state': 'empty',
          'recoveryEligible': false,
        }),
      );
      await _settle();
      expect(rig.app.stage, AppStage.shell);
      expect(rig.app.inventory?.state, VaultState.locked);
      expect(rig.vault.inspections, 3);
      fresh.complete(inventory);
      await running;
      await _settle();

      expect(rig.app.inventoryBusy, isFalse);
      expect(rig.vault.inspections, 3);
      expect(rig.vault.authenticatedInspections, 1);
      expect(rig.app.stage, AppStage.shell);
    },
  );

  testWidgets(
    'background busy retires Home and the next foreground coalesces one observation',
    (tester) async {
      var calls = 0;
      rig.vault.onInventory = () async {
        calls++;
        throw const NativeFailure('vault_busy');
      };
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: rig.app),
        ),
      );

      rig.app.onLifecycle(AppLifecycleState.hidden);
      rig.retireWalletSelection();
      rig.app.onLifecycle(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump();

      expect(calls, 1);
      expect(rig.app.stage, AppStage.loading);
      expect(rig.app.hasLockedVault, isFalse);
      expect(find.byType(HomeScreen), findsNothing);
      expect(rig.vault.walletLocks, 0);
      await tester.pump(const Duration(milliseconds: 20));
      expect(
        calls,
        1,
        reason: 'passive failures must not schedule timer retries',
      );

      final resumed = Completer<VaultInventory>();
      rig.vault.onInventory = () {
        calls++;
        return resumed.future;
      };
      rig.app.onLifecycle(AppLifecycleState.hidden);
      rig.retireWalletSelection();
      rig.app.onLifecycle(AppLifecycleState.resumed);
      rig.app.onLifecycle(AppLifecycleState.resumed);
      rig.app.onLifecycle(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump();
      expect(calls, 2);

      resumed.complete(
        VaultInventory.fromNative({
          'version': 1,
          'state': 'locked',
          'profile': 'android-strongbox',
          'recoveryEligible': true,
        }),
      );
      await tester.pump();
      await tester.pump();
      expect(rig.app.stage, AppStage.shell);
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(find.byType(StorageScreen), findsNothing);
      expect(rig.vault.walletLocks, 0);
      expect(rig.vault.authenticatedInspections, 2);
    },
  );

  for (final code in ['vault_busy', 'vault_inactive']) {
    testWidgets(
      'manual inspect $code does not prompt-loop but a new foreground re-enters once',
      (tester) async {
        rig.vault.onInspect = () => Future.error(NativeFailure(code));
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: ProductShell(controller: rig.app),
          ),
        );

        await rig.app.inspectStorage();
        await tester.pump();
        expect(rig.vault.authenticatedInspections, 2);
        expect(rig.app.stage, AppStage.shell);
        expect(rig.app.inventory?.state, VaultState.locked);
        expect(find.byType(HomeScreen), findsOneWidget);
        expect(find.byType(StorageScreen), findsNothing);

        await tester.pump(const Duration(milliseconds: 20));
        expect(rig.vault.authenticatedInspections, 2);

        rig.vault.onInventory = () async => VaultInventory.fromNative({
          'version': 1,
          'state': 'locked',
          'profile': 'android-strongbox',
          'recoveryEligible': true,
        });
        final reentryStarted = Completer<void>();
        final reentry = Completer<VaultInventory>();
        rig.vault.onInspect = () {
          reentryStarted.complete();
          return reentry.future;
        };
        rig.app.onLifecycle(AppLifecycleState.hidden);
        rig.retireWalletSelection();
        rig.app.onLifecycle(AppLifecycleState.resumed);
        for (var i = 0; i < 10 && !reentryStarted.isCompleted; i++) {
          await tester.pump();
        }
        expect(
          reentryStarted.isCompleted,
          isTrue,
          reason:
              'stage=${rig.app.stage} locks=${rig.vault.walletLocks} '
              'inventory=${rig.vault.inspections} busy=${rig.app.inventoryBusy}',
        );
        expect(rig.vault.authenticatedInspections, 3);
        expect(rig.vault.walletLocks, 0);
        reentry.complete(
          VaultInventory.fromNative({
            'version': 1,
            'state': 'locked',
            'profile': 'android-strongbox',
            'recoveryEligible': true,
          }),
        );
        await tester.pump();
        await tester.pump();

        expect(rig.vault.authenticatedInspections, 3);
        expect(rig.vault.inspections, 2);
        expect(rig.app.stage, AppStage.shell);
        expect(rig.vault.walletLocks, 0);
      },
    );
  }

  test(
    'stale successful inventory completion cannot escape a newer cleanup fault',
    () async {
      final pending = Completer<VaultInventory>();
      rig.vault.onInventory = () => pending.future;
      final staleObservation = rig.app.refreshInventory();
      await _settle();
      expect(rig.app.inventoryBusy, isTrue);

      await rig.app.requests.start();
      expect(rig.app.requests.hasOwner, isTrue);
      rig.request.onCancel = (_) =>
          Future.error(const NativeFailure('vault_storage'));
      await rig.app.requests.close();
      await _settle();
      expect(rig.app.stage, AppStage.storageBlocked);

      pending.complete(
        VaultInventory.fromNative({
          'version': 1,
          'state': 'locked',
          'profile': 'android-strongbox',
          'recoveryEligible': true,
        }),
      );
      await staleObservation;
      await _settle();

      expect(rig.app.stage, AppStage.storageBlocked);
      expect(
        rig.app.storageProblem.title,
        'This step could not be closed safely',
      );
    },
  );

  test(
    'closing keyless account consent routes performs no inventory read',
    () async {
      final baseline = rig.vault.inspections;

      rig.app.openAccountReveal();
      expect(rig.app.stage, AppStage.accountReveal);
      await rig.app.closeAccountReveal();
      expect(rig.app.stage, AppStage.shell);
      expect(rig.account.reveals, isEmpty);
      expect(rig.vault.inspections, baseline);

      expect(rig.app.stage, AppStage.shell);
      expect(rig.vault.inspections, baseline);
    },
  );
}
