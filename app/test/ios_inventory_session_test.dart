import 'package:vizor_vault/core/copy/vault_copy.dart';

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/custody_fault.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/native_support_diagnostic.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/vault_controller.dart';

import 'support/address_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/phrase_fakes.dart';
import 'support/request_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/passphrase_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late VaultController signer;
  late MemoryVaultService vault;
  late RecordingAccountService account;
  late RecordingPhraseService phrase;
  late RecordingSharedSpendService request;
  late RecordingAddressService address;
  late RecordingSessionStates walletSelections;
  late AppController app;
  var retirementEpoch = 0;

  VaultInventory lockedInventory() => VaultInventory.fromNative({
    'version': 1,
    'state': 'locked',
    'profile': 'ios-keychain-device-passcode',
    'recoveryEligible': true,
  });

  NativeSupportDiagnostic diagnostic(String phase, String reason) =>
      NativeSupportDiagnostic.fromNative({
        'version': 1,
        'phase': phase,
        'reason': reason,
      });

  setUp(() {
    signer = VaultController(CustodyObservationNative());
    vault = MemoryVaultService();
    // Occupancy is public; only the separate native entry can select a wallet.
    vault.onInventory = () async => lockedInventory();
    vault.onInspect = () async => lockedInventory();
    account = RecordingAccountService();
    phrase = RecordingPhraseService();
    request = RecordingSharedSpendService()..installChannel();
    address = RecordingAddressService();
    walletSelections = vault.sessions;
    app = AppController(
      signer,
      passphraseService: PassphraseFake(sessions: vault.sessions),
      vaultService: vault,

      accountService: account,
      phraseService: phrase,
      sharedSpendService: request,
      requestCameraService: RequestCamera(),
      addressService: address,
      addressCameraService: RequestCamera(),
    );
  });

  tearDown(() async {
    await app.requests.close();
    await app.addresses.close();
    app.dispose();
    signer.dispose();
    await account.privacy.close();
    await request.dispose();
    await address.privacy.close();
    await walletSelections.close();
  });

  void retireWalletSelection() => walletSelections.retire(++retirementEpoch);

  Future<void> unlock() async {
    await app.refreshInventory();
    expect(app.stage, AppStage.shell);
    expect(app.hasLockedVault, isTrue);
    expect(vault.authenticatedInspections, 1);
  }

  test('cold entry authenticates once and routes use metadata only', () async {
    await unlock();
    app.openAccountReveal();
    await app.closeAccountReveal();
    expect(app.stage, AppStage.shell);
    app.openPhraseView();
    await app.closePhraseView();
    expect(app.stage, AppStage.shell);
    await app.openRequestReview();
    await app.closeRequestReview();
    expect(app.stage, AppStage.shell);
    app.openAddressCheck();
    await app.closeAddressCheck();
    expect(app.stage, AppStage.shell);
    app.openRecoveryGuide();
    await app.closeRecoveryGuide();
    expect(app.stage, AppStage.shell);
    // Scan-only request and address cancellation already cross their exact
    // native cleanup barriers. They do not need another storage observation.
    expect(vault.inspections, 1);
    expect(vault.authenticatedInspections, 1);
    expect(account.reveals, isEmpty);
    expect(phrase.launches, isEmpty);
    expect(request.approvals, isEmpty);
  });

  test('cold inspection keeps its failure separate from a later passive inventory failure', () async {
    vault.onInspect = () => Future.error(
      NativeFailure(
        'vault_denied',
        diagnostic: diagnostic('protected-read', 'auth-failed'),
      ),
    );
    await app.refreshInventory();
    expect(app.storageProblem.title, 'Storage could not be checked');
    expect(app.storageProblem.entryInspectionCode, 'vault_denied');
    expect(
      app.storageProblem.entryInspectionDiagnostic?.phase,
      'protected-read',
    );
    expect(app.storageProblem.entryInspectionDiagnostic?.reason, 'auth-failed');
    expect(app.storageProblem.inspectionCode, isNull);
    expect(app.storageProblem.inventoryDiagnostic, isNull);

    vault.onInventory = () => Future.error(
      NativeFailure(
        'vault_inventory_unavailable',
        diagnostic: diagnostic('inventory', 'viewing-absent'),
      ),
    );
    await app.refreshInventory();
    final problem = app.storageProblem;
    expect(problem.title, 'Storage could not be checked');
    expect(problem.entryInspectionCode, 'vault_denied');
    expect(problem.entryInspectionDiagnostic?.phase, 'protected-read');
    expect(problem.entryInspectionDiagnostic?.reason, 'auth-failed');
    expect(problem.inspectionCode, VaultInspectionCode.channelUnavailable);
    expect(problem.inventoryDiagnostic?.phase, 'inventory');
    expect(problem.inventoryDiagnostic?.reason, 'viewing-absent');
  });

  test(
    'cold nonlocked authentication code survives a later passive failure',
    () async {
      vault.onInspect = () async => VaultInventory.fromNative({
        'version': 1,
        'state': 'unavailable',
        'recoveryEligible': false,
        'inspectionCode': 'IOS-K03',
      });
      await app.refreshInventory();
      expect(app.storageProblem.title, 'Storage could not be checked');
      expect(app.storageProblem.entryInspectionCode, 'IOS-K03');
      expect(app.storageProblem.inspectionCode, isNull);

      vault.onInventory = () =>
          Future.error(const NativeFailure('vault_inventory_unavailable'));
      await app.refreshInventory();
      expect(app.storageProblem.entryInspectionCode, 'IOS-K03');
      expect(
        app.storageProblem.inspectionCode,
        VaultInspectionCode.channelUnavailable,
      );
    },
  );

  for (final entry in {
    CustodyFaultKind.missing: 'vault_custody_missing',
    CustodyFaultKind.corrupt: 'vault_custody_corrupt',
  }.entries) {
    test(
      'cold typed ${entry.key.name} custody fault remains primary',
      () async {
        final original = diagnostic(
          'protected-attributes',
          entry.key == CustodyFaultKind.missing ? 'missing' : 'corrupt',
        );
        vault.onInspect = () => Future.error(
          entry.key == CustodyFaultKind.missing
              ? CustodyFault.missing(diagnostic: original)
              : CustodyFault.corrupt(diagnostic: original),
        );
        await app.refreshInventory();
        expect(app.custodyFault?.kind, entry.key);
        expect(app.storageProblem.entryInspectionCode, entry.value);
        expect(
          app.storageProblem.entryInspectionDiagnostic?.phase,
          'protected-attributes',
        );
        expect(app.storageProblem.inspectionCode, isNull);

        vault.onInventory = () => Future.error(
          CustodyFault.corrupt(
            diagnostic: diagnostic('protected-payload', 'corrupt'),
          ),
        );
        await app.refreshInventory();
        expect(app.custodyFault?.kind, entry.key);
        expect(app.storageProblem.entryInspectionCode, entry.value);
        expect(
          app.storageProblem.entryInspectionDiagnostic?.phase,
          'protected-attributes',
        );
        expect(
          app.storageProblem.inventoryDiagnostic?.phase,
          'protected-payload',
        );
      },
    );
  }

  test('explicit retry clears stale entry context and replaces only its current result', () async {
    vault.onInspect = () => Future.error(
      NativeFailure(
        'vault_denied',
        diagnostic: diagnostic('protected-read', 'denied'),
      ),
    );
    await app.refreshInventory();
    expect(app.storageProblem.entryInspectionCode, 'vault_denied');

    final retryResult = Completer<VaultInventory>();
    vault.onInspect = () => retryResult.future;
    final retry = app.inspectStorage();
    await Future<void>.delayed(Duration.zero);
    expect(app.storageProblem.entryInspectionCode, isNull);
    retryResult.completeError(
      NativeFailure(
        'vault_expired',
        diagnostic: diagnostic('viewing-install', 'expired'),
      ),
    );
    await retry;
    expect(app.storageProblem.entryInspectionCode, 'vault_expired');
    expect(
      app.storageProblem.entryInspectionDiagnostic?.phase,
      'viewing-install',
    );

    vault.onInspect = () async => lockedInventory();
    await app.inspectStorage();
    expect(app.stage, AppStage.shell);
    expect(app.storageProblem.entryInspectionCode, isNull);
  });

  test(
    'backgrounded stale inspection cannot republish its diagnostic',
    () async {
      vault.onInspect = () => Future.error(
        NativeFailure(
          'vault_denied',
          diagnostic: diagnostic('protected-read', 'denied'),
        ),
      );
      await app.refreshInventory();
      expect(app.storageProblem.entryInspectionCode, 'vault_denied');

      final staleResult = Completer<VaultInventory>();
      vault.onInspect = () => staleResult.future;
      final retry = app.inspectStorage();
      await Future<void>.delayed(Duration.zero);
      expect(app.storageProblem.entryInspectionCode, isNull);
      app.onLifecycle(AppLifecycleState.paused);
      retireWalletSelection();
      staleResult.completeError(
        NativeFailure(
          'vault_expired',
          diagnostic: diagnostic('viewing-install', 'expired'),
        ),
      );
      vault.onInspect = () async => lockedInventory();
      app.onLifecycle(AppLifecycleState.resumed);
      await retry;
      await Future<void>.delayed(Duration.zero);
      expect(app.storageProblem.entryInspectionCode, isNull);
      expect(app.storageProblem.entryInspectionDiagnostic, isNull);
      expect(vault.walletLocks, 0);
      expect(vault.authenticatedInspections, 3);
    },
  );

  test('viewing disclosure needs no storage check and words keep a fresh protected intent', () async {
    await unlock();
    app.openAccountReveal();
    app.acknowledgeAccount(true);
    await app.revealAccount();
    expect(account.reveals, hasLength(1));
    expect(app.accountDisplay, isNull);
    expect(app.accountMessage, isNull);
    await app.closeAccountReveal();
    expect(app.stage, AppStage.shell);
    expect(vault.inspections, 1);
    app.openPhraseView();
    app.acknowledgePhrase(true);
    phrase.onLaunch = () => Future.error(const NativeFailure('vault_denied'));
    await app.launchPhraseView();
    expect(phrase.launches, hasLength(1));
    expect(app.phraseMessage, AppMessage.phraseIncompleteActive);
    await app.closePhraseView();
    expect(app.stage, AppStage.shell);
    expect(vault.inspections, 2);
    expect(vault.authenticatedInspections, 1);
  });

  test(
    'a ready native process still supplies one strict opened inspection',
    () async {
      await app.refreshInventory();
      expect(app.stage, AppStage.shell);
      expect(vault.inspections, 1);
      expect(vault.authenticatedInspections, 1);
    },
  );

  for (final failure in ['vault_cancelled', 'vault_denied', 'vault_expired']) {
    test(
      'cold $failure does not prompt-loop without a new foreground',
      () async {
        vault.onInspect = () async => throw NativeFailure(failure);
        await app.refreshInventory();
        expect(app.stage, AppStage.storageBlocked);
        expect(app.storageProblem.title, switch (failure) {
          'vault_cancelled' => 'Enter this vault’s PIN or password',
          'vault_expired' => 'Unlock timed out',
          _ => 'Storage could not be checked',
        });
        expect(vault.authenticatedInspections, 1);

        app.onLifecycle(AppLifecycleState.inactive);
        app.onLifecycle(AppLifecycleState.resumed);
        await Future<void>.delayed(Duration.zero);
        expect(app.stage, AppStage.storageBlocked);
        expect(vault.authenticatedInspections, 1);

        vault.onInspect = () async => lockedInventory();
        await app.inspectStorage();
        expect(app.stage, AppStage.shell);
        expect(vault.authenticatedInspections, 2);
      },
    );
  }

  test(
    'a cancelled entry cannot hide a later passive storage failure',
    () async {
      vault.onInspect = () async =>
          throw const NativeFailure('vault_cancelled');
      await app.refreshInventory();
      expect(app.storageProblem.isEntryCancelled, isTrue);
      expect(app.storageProblem.entryInspectionCode, 'vault_cancelled');
      expect(app.storageProblem.requiresRestart, isFalse);
      vault.onInventory = () async =>
          throw const NativeFailure('vault_storage');
      await app.refreshInventory();
      expect(app.storageProblem.entryInspectionCode, 'vault_cancelled');
      expect(app.storageProblem.isEntryCancelled, isFalse);
      expect(app.storageProblem.requiresRestart, isTrue);
      expect(app.storageProblem.title, 'Storage could not be checked');
    },
  );

  test('cold prompt completion stays covered until the host resumes', () async {
    final result = Completer<VaultInventory>();
    vault.onInspect = () => result.future;
    final entry = app.refreshInventory();
    await Future<void>.delayed(Duration.zero);
    expect(vault.authenticatedInspections, 1);
    app.onLifecycle(AppLifecycleState.inactive);
    result.complete(lockedInventory());
    await Future<void>.delayed(Duration.zero);
    expect(app.stage, AppStage.loading);
    expect(app.hasLockedVault, isFalse);
    app.onLifecycle(AppLifecycleState.resumed);
    await entry;
    expect(app.stage, AppStage.shell);
    expect(vault.authenticatedInspections, 1);
  });

  for (final failure in ['vault_cancelled', 'vault_inactive']) {
    test(
      'real background retires a pending entry before late $failure',
      () async {
        final result = Completer<VaultInventory>();
        vault.onInspect = () => result.future;
        final entry = app.refreshInventory();
        await Future<void>.delayed(Duration.zero);
        expect(vault.authenticatedInspections, 1);
        app.onLifecycle(AppLifecycleState.inactive);
        app.onLifecycle(AppLifecycleState.hidden);
        app.onLifecycle(AppLifecycleState.paused);
        retireWalletSelection();
        vault.onInspect = () async => lockedInventory();
        app.onLifecycle(AppLifecycleState.resumed);
        result.completeError(
          NativeFailure(
            failure,
            diagnostic: diagnostic('inventory', 'inactive'),
          ),
        );
        await entry;
        for (var i = 0; i < 10; i++) {
          await Future<void>.delayed(Duration.zero);
        }
        expect(app.stage, AppStage.shell);
        expect(app.storageProblem.entryInspectionCode, isNull);
        expect(vault.authenticatedInspections, 2);
      },
    );
  }

  test(
    'a late cold inventory cannot start protected access in the background',
    () async {
      final metadata = Completer<VaultInventory>();
      vault.onInventory = () => metadata.future;
      final entry = app.refreshInventory();
      await Future<void>.delayed(Duration.zero);
      app.onLifecycle(AppLifecycleState.hidden);
      metadata.completeError(const NativeFailure('vault_unavailable'));
      await entry;
      expect(vault.authenticatedInspections, 0);
      expect(app.hasLockedVault, isFalse);
    },
  );

  test(
    'an established opened context accepts passive locked inventory',
    () async {
      await unlock();
      await app.refreshInventory();
      expect(app.stage, AppStage.shell);
      expect(app.hasLockedVault, isTrue);
      expect(vault.inspections, 2);
      expect(vault.authenticatedInspections, 1);
    },
  );

  test(
    'inactivity preserves selection but actual retirement locks and re-enters',
    () async {
      await unlock();
      app.onLifecycle(AppLifecycleState.inactive);
      app.onLifecycle(AppLifecycleState.resumed);
      await Future<void>.delayed(Duration.zero);
      expect(app.stage, AppStage.shell);
      // Transient inactivity preserves the verified selection without a second read.
      expect(vault.inspections, 1);
      app.onLifecycle(AppLifecycleState.hidden);
      retireWalletSelection();
      app.onLifecycle(AppLifecycleState.paused);
      app.onLifecycle(AppLifecycleState.resumed);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(vault.inspections, 2);
      expect(app.stage, AppStage.shell);
      expect(app.hasLockedVault, isTrue);
      expect(vault.walletLocks, 0);
      expect(vault.authenticatedInspections, 2);
    },
  );

  test('an explicit inspection cannot conceal a newly missing vault', () async {
    await unlock();
    vault.onInspect = () async => VaultInventory.fromNative({
      'version': 1,
      'state': 'missing',
      'recoveryEligible': false,
      'inspectionCode': 'IOS-K01',
    });
    await app.inspectStorage();
    expect(vault.authenticatedInspections, 2);
    expect(app.stage, AppStage.storageBlocked);
    expect(app.hasLockedVault, isFalse);
    await app.openRequestReview();
    expect(app.stage, AppStage.storageBlocked);
  });

  test(
    'a protected custody fault cannot be cleared by cached or fresh metadata',
    () async {
      await unlock();
      app.openPhraseView();
      app.acknowledgePhrase(true);
      phrase.onLaunch = () => Future.error(const CustodyFault.corrupt());
      await app.launchPhraseView();
      expect(app.stage, AppStage.storageBlocked);
      expect(app.hasLockedVault, isFalse);
      vault.onInventory = vault.onInspect;
      await app.refreshInventory();
      expect(app.stage, AppStage.storageBlocked);
      expect(app.hasLockedVault, isFalse);
      expect(app.custodyFault?.kind, CustodyFaultKind.corrupt);
    },
  );

  test('unconfirmed private cleanup blocks return before metadata reuse', () async {
    await unlock();
    app.openAccountReveal();
    app.acknowledgeAccount(true);
    // Even denial retains an exact owner until native cancellation is settled.
    account.onCancel = () => Future.error(const NativeFailure('vault_storage'));
    await app.revealAccount();
    await app.closeAccountReveal();
    expect(app.stage, AppStage.storageBlocked);
    expect(app.hasLockedVault, isFalse);
    expect(app.storageProblem.canInspect, isFalse);
  });

  test(
    'Home waits for the exact private cleanup even with verified metadata',
    () async {
      await unlock();
      await app.openRequestReview();
      expect(request.starts, hasLength(1));
      final drained = Completer<void>();
      request.onTerminate = (_) => drained.future;
      final closing = app.closeRequestReview();
      await Future<void>.delayed(Duration.zero);
      expect(app.stage, AppStage.requestReview);
      expect(app.requests.hasOwner, isTrue);
      expect(vault.inspections, 1);
      vault.onInventory = () => Future.error(const NativeFailure('vault_busy'));
      drained.complete();
      await closing;
      expect(app.stage, AppStage.shell);
      expect(app.requests.hasOwner, isFalse);
      expect(request.terminated, request.starts);
      expect(request.cancellations, isEmpty);
      expect(
        request.channelCalls.map((call) => call.method),
        isNot(contains('acknowledgeSharedSpendHidden')),
      );
      expect(vault.inspections, 1);
      expect(vault.authenticatedInspections, 1);
    },
  );
}
