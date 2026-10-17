import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/custody_fault.dart';
import 'package:seal/data/native_service.dart';
import 'package:seal/data/vault_service.dart';
import 'package:seal/ui/app_controller.dart';
import 'package:seal/ui/seal_controller.dart';

import 'support/address_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/phrase_fakes.dart';
import 'support/request_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/passphrase_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SealController signer;
  late MemoryVaultService vault;
  late RecordingAccountService account;
  late RecordingPhraseService phrase;
  late RecordingSharedSpendService request;
  late RecordingAddressService address;
  late AppController app;
  late bool viewingReady;

  VaultInventory lockedInventory() => VaultInventory.fromNative({
    'version': 1,
    'state': 'locked',
    'profile': 'ios-keychain-device-passcode',
    'recoveryEligible': true,
  });

  setUp(() {
    signer = SealController(CustodyObservationNative());
    vault = MemoryVaultService();
    viewingReady = false;
    vault.onInventory = () async {
      if (!viewingReady) {
        throw const NativeFailure('vault_authentication_required');
      }
      return lockedInventory();
    };
    vault.onInspect = () async {
      viewingReady = true;
      return lockedInventory();
    };
    account = RecordingAccountService();
    phrase = RecordingPhraseService();
    request = RecordingSharedSpendService()..installChannel();
    address = RecordingAddressService();
    app = AppController(
      signer,
      passphraseService: PassphraseFake(),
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
  });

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
    expect(vault.inspections, 6);
    expect(vault.authenticatedInspections, 1);
    expect(account.reveals, isEmpty);
    expect(phrase.launches, isEmpty);
    expect(request.approvals, isEmpty);
  });

  test(
    'a verified session never substitutes for protected authentication',
    () async {
      await unlock();
      app.openAccountReveal();
      app.acknowledgeAccount(true);
      await app.revealAccount();
      expect(account.reveals, hasLength(1));
      expect(app.accountDisplay, isNull);
      expect(app.accountMessage, contains('cancelled'));
      await app.closeAccountReveal();
      expect(app.stage, AppStage.shell);
      app.openPhraseView();
      app.acknowledgePhrase(true);
      phrase.onLaunch = () => Future.error(const NativeFailure('vault_denied'));
      await app.launchPhraseView();
      expect(phrase.launches, hasLength(1));
      expect(app.phraseMessage, contains('denied'));
      await app.closePhraseView();
      expect(app.stage, AppStage.shell);
      expect(vault.inspections, 4);
      expect(vault.authenticatedInspections, 1);
    },
  );

  test('a ready native process opens without another protected read', () async {
    viewingReady = true;
    await app.refreshInventory();
    expect(app.stage, AppStage.shell);
    expect(vault.inspections, 1);
    expect(vault.authenticatedInspections, 0);
  });

  for (final failure in ['vault_cancelled', 'vault_denied', 'vault_expired']) {
    test('cold $failure requires an explicit retry after resume', () async {
      vault.onInspect = () async => throw NativeFailure(failure);
      await app.refreshInventory();
      expect(app.stage, AppStage.storageBlocked);
      expect(app.storageProblem.title, 'Vault locked');
      expect(vault.authenticatedInspections, 1);

      app.onLifecycle(AppLifecycleState.inactive);
      app.onLifecycle(AppLifecycleState.hidden);
      app.onLifecycle(AppLifecycleState.paused);
      app.onLifecycle(AppLifecycleState.resumed);
      await Future<void>.delayed(Duration.zero);
      expect(app.stage, AppStage.storageBlocked);
      expect(vault.authenticatedInspections, 1);

      vault.onInspect = () async {
        viewingReady = true;
        return lockedInventory();
      };
      await app.inspectStorage();
      expect(app.stage, AppStage.shell);
      expect(vault.authenticatedInspections, 2);
    });
  }

  test('cold prompt completion stays covered until the host resumes', () async {
    final result = Completer<VaultInventory>();
    vault.onInspect = () => result.future;
    final entry = app.refreshInventory();
    await Future<void>.delayed(Duration.zero);
    expect(vault.authenticatedInspections, 1);
    app.onLifecycle(AppLifecycleState.inactive);
    viewingReady = true;
    result.complete(lockedInventory());
    await Future<void>.delayed(Duration.zero);
    expect(app.stage, AppStage.loading);
    expect(app.hasLockedVault, isFalse);
    app.onLifecycle(AppLifecycleState.resumed);
    await entry;
    expect(app.stage, AppStage.shell);
    expect(vault.authenticatedInspections, 1);
  });

  test(
    'a late cold inventory cannot start protected access in the background',
    () async {
      final metadata = Completer<VaultInventory>();
      vault.onInventory = () => metadata.future;
      final entry = app.refreshInventory();
      await Future<void>.delayed(Duration.zero);
      app.onLifecycle(AppLifecycleState.hidden);
      metadata.completeError(
        const NativeFailure('vault_authentication_required'),
      );
      await entry;
      expect(vault.authenticatedInspections, 0);
      expect(app.hasLockedVault, isFalse);
    },
  );

  test(
    'an established context never triggers automatic bootstrap again',
    () async {
      await unlock();
      viewingReady = false;
      await app.refreshInventory();
      expect(app.stage, AppStage.storageBlocked);
      expect(app.hasLockedVault, isFalse);
      expect(vault.authenticatedInspections, 1);
    },
  );

  test('native viewing readiness survives inactivity and background without authentication', () async {
    await unlock();
    app.onLifecycle(AppLifecycleState.inactive);
    app.onLifecycle(AppLifecycleState.resumed);
    await Future<void>.delayed(Duration.zero);
    expect(app.stage, AppStage.shell);
    expect(vault.inspections, 2);
    app.onLifecycle(AppLifecycleState.hidden);
    app.onLifecycle(AppLifecycleState.paused);
    app.onLifecycle(AppLifecycleState.resumed);
    await Future<void>.delayed(Duration.zero);
    expect(vault.inspections, 3);
    expect(app.stage, AppStage.shell);
    expect(app.hasLockedVault, isTrue);
    expect(vault.authenticatedInspections, 1);
  });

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
      request.onCancel = (_) => drained.future;
      final closing = app.closeRequestReview();
      await Future<void>.delayed(Duration.zero);
      expect(app.stage, AppStage.requestReview);
      expect(app.requests.hasOwner, isTrue);
      expect(vault.inspections, 1);
      drained.complete();
      await closing;
      expect(app.stage, AppStage.shell);
      expect(app.requests.hasOwner, isFalse);
      expect(request.cancellations, request.starts);
      expect(request.acknowledgements.map((entry) => entry.id), request.starts);
      expect(
        request.acknowledgements.map((entry) => entry.displayId),
        everyElement(isNull),
      );
      expect(vault.inspections, 2);
      expect(vault.authenticatedInspections, 1);
    },
  );
}
