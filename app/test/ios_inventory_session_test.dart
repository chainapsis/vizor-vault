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

void main() {
  late SealController signer;
  late MemoryVaultService vault;
  late RecordingAccountService account;
  late RecordingPhraseService phrase;
  late RecordingReviewScanService request;
  late RecordingAddressService address;
  late AppController app;

  setUp(() {
    signer = SealController(CustodyObservationNative());
    vault = MemoryVaultService();
    vault.onInventory = () async => VaultInventory.fromNative({
      'version': 1,
      'state': 'unavailable',
      'inspectionCode': 'IOS-K03',
    });
    vault.onInspect = () async => VaultInventory.fromNative({
      'version': 1,
      'state': 'locked',
      'profile': 'ios-keychain-user-presence',
    });
    account = RecordingAccountService();
    phrase = RecordingPhraseService();
    request = RecordingReviewScanService();
    address = RecordingAddressService();
    app = AppController(
      signer,
      vaultService: vault,
      accountService: account,
      phraseService: phrase,
      reviewScanService: request,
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
    await request.privacy.close();
    await address.privacy.close();
  });

  Future<void> unlock() async {
    await app.refreshInventory();
    expect(app.stage, AppStage.shell);
    expect(app.hasLockedVault, isTrue);
    expect(vault.inspections, 1);
    expect(vault.authenticatedInspections, 1);
  }

  test('returning from basic routes reuses the verified entry session', () async {
    await unlock();
    app.openAccountReveal();
    await app.closeAccountReveal();
    expect(app.stage, AppStage.shell);
    app.openPhraseView();
    await app.closePhraseView();
    expect(app.stage, AppStage.shell);
    app.openRequestReview();
    await app.closeRequestReview();
    expect(app.stage, AppStage.shell);
    app.openAddressCheck();
    await app.closeAddressCheck();
    expect(app.stage, AppStage.shell);
    app.openRecoveryGuide();
    await app.closeRecoveryGuide();
    expect(app.stage, AppStage.shell);
    expect(vault.inspections, 1);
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
      expect(vault.inspections, 1);
      expect(vault.authenticatedInspections, 1);
    },
  );

  test(
    'temporary inactivity preserves the entry session but background reauthenticates',
    () async {
      await unlock();
      app.onLifecycle(AppLifecycleState.inactive);
      app.onLifecycle(AppLifecycleState.resumed);
      await Future<void>.delayed(Duration.zero);
      expect(app.stage, AppStage.shell);
      expect(vault.inspections, 1);
      expect(vault.authenticatedInspections, 1);
      app.onLifecycle(AppLifecycleState.hidden);
      app.onLifecycle(AppLifecycleState.paused);
      app.onLifecycle(AppLifecycleState.resumed);
      await Future<void>.delayed(Duration.zero);
      expect(vault.inspections, 2);
      expect(app.stage, AppStage.shell);
      expect(app.hasLockedVault, isTrue);
      expect(vault.authenticatedInspections, 2);
    },
  );

  test(
    'automatic entry denial stays locked until an explicit retry succeeds',
    () async {
      var attempts = 0;
      vault.onInspect = () async {
        attempts++;
        if (attempts == 1) throw const NativeFailure('vault_denied');
        return VaultInventory.fromNative({
          'version': 1,
          'state': 'locked',
          'profile': 'ios-keychain-user-presence',
        });
      };

      await app.refreshInventory();
      expect(app.stage, AppStage.storageBlocked);
      expect(app.hasLockedVault, isFalse);
      expect(app.requiresInventoryAuthentication, isTrue);
      expect(vault.inspections, 1);
      expect(vault.authenticatedInspections, 1);
      await Future<void>.delayed(Duration.zero);
      expect(vault.authenticatedInspections, 1);

      await app.inspectStorage();
      expect(app.stage, AppStage.shell);
      expect(app.hasLockedVault, isTrue);
      expect(app.requiresInventoryAuthentication, isFalse);
      expect(vault.inspections, 1);
      expect(vault.authenticatedInspections, 2);
    },
  );

  test(
    'background discards stale authentication before a fresh entry succeeds',
    () async {
      final first = Completer<VaultInventory>();
      final second = Completer<VaultInventory>();
      var attempts = 0;
      vault.onInspect = () => ++attempts == 1 ? first.future : second.future;

      final initial = app.refreshInventory();
      await Future<void>.delayed(Duration.zero);
      expect(app.stage, AppStage.storageBlocked);
      expect(vault.authenticatedInspections, 1);

      app.onLifecycle(AppLifecycleState.paused);
      first.complete(
        VaultInventory.fromNative({
          'version': 1,
          'state': 'locked',
          'profile': 'ios-keychain-user-presence',
        }),
      );
      await Future<void>.delayed(Duration.zero);
      expect(app.stage, AppStage.storageBlocked);
      expect(app.hasLockedVault, isFalse);

      app.onLifecycle(AppLifecycleState.resumed);
      await initial;
      await Future<void>.delayed(Duration.zero);
      expect(vault.inspections, 2);
      expect(vault.authenticatedInspections, 2);
      expect(app.stage, AppStage.storageBlocked);
      expect(app.hasLockedVault, isFalse);

      second.complete(
        VaultInventory.fromNative({
          'version': 1,
          'state': 'locked',
          'profile': 'ios-keychain-user-presence',
        }),
      );
      await Future<void>.delayed(Duration.zero);
      expect(app.stage, AppStage.shell);
      expect(app.hasLockedVault, isTrue);
    },
  );

  test(
    'an explicit inspection checks again instead of using the session',
    () async {
      await unlock();
      vault.onInventory = () async => VaultInventory.fromNative({
        'version': 1,
        'state': 'missing',
        'inspectionCode': 'IOS-K01',
      });
      await app.inspectStorage();
      expect(vault.inspections, 2);
      expect(app.stage, AppStage.storageBlocked);
      expect(app.hasLockedVault, isFalse);
      app.openRequestReview();
      expect(app.stage, AppStage.storageBlocked);
    },
  );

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
      app.openRequestReview();
      await app.requests.start();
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
      expect(request.acknowledgements, request.starts);
      expect(vault.inspections, 1);
      expect(vault.authenticatedInspections, 1);
    },
  );
}
