import 'support/retirement_fakes.dart';

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/passphrase_service.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/retirement_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/main.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/vault_controller.dart';

import 'support/custody_fakes.dart';
import 'support/address_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/passphrase_fakes.dart';

final class RecordingAccountDisplayNameStore
    implements AccountDisplayNameStore {
  AccountDisplayName? stored;
  int loads = 0;
  int saves = 0;
  int clears = 0;
  Future<AccountDisplayName?> Function()? onLoad;
  Future<void> Function(AccountDisplayName name)? onSave;

  @override
  Future<AccountDisplayName?> load() async {
    loads++;
    return onLoad == null ? stored : await onLoad!();
  }

  @override
  Future<void> save(AccountDisplayName name) async {
    saves++;
    if (onSave != null) await onSave!(name);
    stored = name;
  }

  @override
  Future<void> clear() async {
    clears++;
    stored = null;
  }
}

final class UncertainRetirementService implements RetirementService {
  int launches = 0;
  int cancellations = 0;

  @override
  Future<RetirementStatus> launch(String id) async {
    launches++;
    throw const NativeFailure('retirement_unconfirmed');
  }

  @override
  Future<RetirementStatus> cancel(String id) async {
    cancellations++;
    return RetirementStatus.absent;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late CustodyObservationNative native;
  late VaultController signer;
  late MemoryVaultService vault;
  late RecordingAccountDisplayNameStore names;
  late UncertainRetirementService retirement;
  late PassphraseFake passphrase;
  late AppController app;

  setUp(() {
    native = CustodyObservationNative();
    signer = VaultController(native);
    vault = MemoryVaultService(
      state: VaultState.locked,
      profile: RecoveryProfile.androidStrongBox.wireId,
    );
    names = RecordingAccountDisplayNameStore()
      ..stored = AccountDisplayName.fromLocalInput('Main');
    retirement = UncertainRetirementService();
    passphrase = PassphraseFake();
    app = AppController(
      signer,
      passphraseService: passphrase,
      vaultService: vault,
      retirementService: retirement,
      networkService: RemovalNetworkService(),
      accountService: RecordingAccountService(),
      accountDisplayNameStore: names,
      addressService: RecordingAddressService(),
      sharedSpendService: RecordingSharedSpendService(),
    );
  });

  tearDown(() {
    app.dispose();
    signer.dispose();
  });

  Future<void> settleUntil(bool Function() ready) async {
    for (var attempt = 0; attempt < 100 && !ready(); attempt++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(ready(), isTrue, reason: 'Expected controller transition to settle');
  }

  VaultInventory lockedInventory() => VaultInventory.fromNative({
    'version': 1,
    'state': VaultState.locked.name,
    'profile': RecoveryProfile.androidStrongBox.wireId,
    'recoveryEligible': true,
  });

  test(
    'verified locked inventory loads authoritative presentation labels',
    () async {
      expect(app.accountNameAvailable, isFalse);
      expect(app.accountDisplayName, AccountDisplayName.defaultAccount0);
      expect(app.homeAccountLabel, 'Wallet unavailable');

      await app.refreshInventory();

      expect(app.hasLockedVault, isTrue);
      expect(app.accountNameAvailable, isTrue);
      expect(app.accountDisplayName.customLabel, 'Main');
      expect(app.homeAccountLabel, 'Main (Account 0)');
      expect(app.signingAccountLabel, 'Main (Account 0)');
      expect(names.loads, 1);
    },
  );

  test(
    'failed name read stays unavailable and public refresh retries',
    () async {
      names.onLoad = () => Future.error(const NativeFailure('vault_storage'));

      await app.refreshInventory();

      expect(app.stage, AppStage.shell);
      expect(app.accountNameAvailable, isFalse);
      expect(app.homeAccountLabel, 'Account 0');

      names.onLoad = null;
      await app.refreshAccountName();

      expect(app.accountNameAvailable, isTrue);
      expect(app.accountDisplayName.customLabel, 'Main');
      expect(names.loads, 2);
    },
  );

  test(
    'background invalidates a late alias from the previous security epoch',
    () async {
      final pending = Completer<AccountDisplayName?>();
      names.onLoad = () => pending.future;

      final refreshing = app.refreshInventory();
      while (names.loads == 0) {
        await Future<void>.delayed(Duration.zero);
      }
      app.onLifecycle(AppLifecycleState.paused);
      pending.complete(AccountDisplayName.fromLocalInput('Old vault'));
      await refreshing;

      expect(app.accountNames.value.customLabel, 'Old vault');
      expect(app.accountNameAvailable, isFalse);
      expect(app.accountDisplayName, AccountDisplayName.defaultAccount0);
      expect(app.homeAccountLabel, 'Account 0');
      expect(app.hasViewingContext, isFalse);
    },
  );

  test(
    'foreground refresh keeps the verified Home label without granting access',
    () async {
      await app.refreshInventory();
      expect(app.homeAccountLabel, 'Main (Account 0)');

      final pending = Completer<VaultInventory>();
      vault.onInventory = () => pending.future;
      app.onLifecycle(AppLifecycleState.paused);
      app.onLifecycle(AppLifecycleState.resumed);
      while (vault.inspections < 2) {
        await Future<void>.delayed(Duration.zero);
      }

      expect(app.homeAccountLabel, 'Main (Account 0)');
      expect(app.hasHomePresentation, isTrue);
      expect(app.homeAccessUnavailable, isFalse);
      expect(app.hasViewingContext, isFalse);

      pending.complete(
        VaultInventory.fromNative({
          'version': 1,
          'state': VaultState.locked.name,
          'profile': RecoveryProfile.androidStrongBox.wireId,
          'recoveryEligible': true,
        }),
      );
      while (app.inventoryBusy) {
        await Future<void>.delayed(Duration.zero);
      }

      expect(app.homeAccountLabel, 'Main (Account 0)');
      expect(app.homeAccessUnavailable, isFalse);
      expect(app.hasViewingContext, isTrue);
    },
  );

  test('failed foreground name refresh publishes the access warning', () async {
    await app.refreshInventory();
    names.onLoad = () =>
        Future.error(const NativeFailure('presentation_unavailable'));

    app.onLifecycle(AppLifecycleState.paused);
    app.onLifecycle(AppLifecycleState.resumed);
    while (vault.inspections < 2 || app.inventoryBusy) {
      await Future<void>.delayed(Duration.zero);
    }

    expect(app.hasViewingContext, isTrue);
    expect(app.hasHomePresentation, isTrue);
    expect(app.homeAccessUnavailable, isTrue);
    expect(app.homeAccountLabel, 'Account 0');
  });

  for (final returnBeforeOldRead in [false, true]) {
    test('inactive foreground observation retries after drain '
        '(resume before old result: $returnBeforeOldRead)', () async {
      await app.refreshInventory();
      final oldRead = Completer<VaultInventory>();
      final freshRead = Completer<VaultInventory>();
      vault.onInventory = () =>
          vault.inspections == 2 ? oldRead.future : freshRead.future;

      app.onLifecycle(AppLifecycleState.paused);
      app.onLifecycle(AppLifecycleState.resumed);
      await settleUntil(() => vault.inspections == 2);
      app.onLifecycle(AppLifecycleState.inactive);
      if (returnBeforeOldRead) {
        app.onLifecycle(AppLifecycleState.resumed);
        await Future<void>.delayed(Duration.zero);
        expect(vault.inspections, 2, reason: 'Wait for the old native read');
      }
      oldRead.complete(lockedInventory());
      if (!returnBeforeOldRead) {
        await Future<void>.delayed(Duration.zero);
        expect(vault.inspections, 2);
        app.onLifecycle(AppLifecycleState.resumed);
      }
      await settleUntil(() => vault.inspections == 3);

      expect(app.homeAccountLabel, 'Main (Account 0)');
      expect(app.homeAccessUnavailable, isFalse);
      expect(app.hasViewingContext, isFalse);
      expect(vault.authenticatedInspections, 0);

      freshRead.complete(lockedInventory());
      await settleUntil(() => app.hasViewingContext && !app.inventoryBusy);
      expect(app.homeAccountLabel, 'Main (Account 0)');
      expect(app.homeAccessUnavailable, isFalse);
      expect(vault.inspections, 3);
    });
  }

  test(
    'fresh failure after an interrupted refresh shows the warning',
    () async {
      await app.refreshInventory();
      final oldRead = Completer<VaultInventory>();
      vault.onInventory = () async =>
          vault.inspections == 2 ? await oldRead.future : lockedInventory();
      app.onLifecycle(AppLifecycleState.paused);
      app.onLifecycle(AppLifecycleState.resumed);
      await settleUntil(() => vault.inspections == 2);
      app.onLifecycle(AppLifecycleState.inactive);
      names.onLoad = () =>
          Future.error(const NativeFailure('presentation_unavailable'));
      oldRead.complete(lockedInventory());
      app.onLifecycle(AppLifecycleState.resumed);
      await settleUntil(() => vault.inspections == 3 && !app.inventoryBusy);
      await settleUntil(() => app.homeAccessUnavailable);
      expect(app.stage, AppStage.shell);
      expect(app.hasViewingContext, isTrue);
      expect(app.homeAccountLabel, 'Account 0');
      expect(app.busy, isFalse);
    },
  );

  test('background does not retain the closed passphrase identity', () async {
    await app.refreshInventory();
    await app.openPassphraseWallet();
    expect(app.hasPassphraseWallet, isTrue);
    expect(app.homeAccountLabel, contains('Passphrase'));
    final pending = Completer<VaultInventory>();
    vault.onInventory = () => pending.future;

    app.onLifecycle(AppLifecycleState.paused);
    // The native hidden session ends on real background, unlike an OS prompt.
    passphrase.selected = WalletContextKind.base;
    app.onLifecycle(AppLifecycleState.resumed);
    expect(app.hasViewingContext, isFalse);
    expect(app.homeAccountLabel, 'Main (Account 0)');
    expect(app.homeAccessUnavailable, isFalse);

    pending.complete(lockedInventory());
    await settleUntil(() => app.hasViewingContext && !app.inventoryBusy);
    expect(app.hasPassphraseWallet, isFalse);
    expect(app.homeAccountLabel, 'Main (Account 0)');
  });

  test(
    'unknown write outcome hides the old committed alias until reread',
    () async {
      await app.refreshInventory();
      expect(app.accountNameAvailable, isTrue);

      names.onSave = (name) async {
        names.stored = name;
        throw const NativeFailure('presentation_unavailable');
      };
      await expectLater(
        app.accountNames.saveLocalInput('Native may have applied this'),
        throwsA(isA<NativeFailure>()),
      );

      expect(app.accountNames.value.customLabel, 'Main');
      expect(app.accountNameAvailable, isFalse);
      expect(app.homeAccountLabel, 'Account 0');

      names.onSave = null;
      await app.refreshAccountName();
      expect(app.accountNameAvailable, isTrue);
      expect(
        app.accountDisplayName.customLabel,
        'Native may have applied this',
      );
    },
  );

  test(
    'inventory failure stops presenting a previously verified alias',
    () async {
      await app.refreshInventory();
      vault.onInventory = () =>
          Future.error(const NativeFailure('vault_inventory_unavailable'));

      await app.refreshInventory();

      expect(app.stage, AppStage.storageBlocked);
      expect(app.accountNameAvailable, isFalse);
      expect(app.homeAccountLabel, 'Wallet unavailable');
    },
  );

  test('successful writes update the authoritative public labels', () async {
    await app.refreshInventory();

    await app.accountNames.saveLocalInput('Signing');

    expect(app.accountNameAvailable, isTrue);
    expect(app.homeAccountLabel, 'Signing (Account 0)');
    expect(app.signingAccountLabel, 'Signing (Account 0)');
    expect(names.saves, 1);
  });

  test(
    'uncertain retirement hides the alias without clearing native metadata',
    () async {
      await app.refreshInventory();
      app.openRetirement();

      expect(app.stage, AppStage.retirement);
      expect(app.accountNameAvailable, isFalse);
      expect(names.clears, 0);

      await app.launchRetirement();

      expect(app.stage, AppStage.retirement);
      expect(app.canCheckRetirement, isTrue);
      expect(app.canLaunchRetirement, isFalse);
      expect(app.canAttemptRecovery, isFalse);
      expect(app.accountNameAvailable, isFalse);
      expect(retirement.launches, 1);
      expect(retirement.cancellations, 1);
      expect(names.clears, 0);
    },
  );

  test(
    'closing retirement refreshes only the alias in a verified session',
    () async {
      vault.profile = RecoveryProfile.iosKeychain.wireId;
      await app.refreshInventory();
      expect(vault.inspections, 1);
      expect(names.loads, 1);

      app.openRetirement();
      await app.closeRetirement();

      expect(app.stage, AppStage.shell);
      expect(app.accountNameAvailable, isTrue);
      expect(app.homeAccountLabel, 'Main (Account 0)');
      expect(vault.inspections, 1);
      expect(names.loads, 2);
    },
  );

  test('VaultApp accepts an injected account display-name store', () {
    final widget = VaultApp(
      passphraseService: PassphraseFake(),
      controller: signer,
      accountDisplayNameStore: names,
    );

    expect(widget.accountDisplayNameStore, same(names));
  });
}
