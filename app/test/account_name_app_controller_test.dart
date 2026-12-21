import 'support/account_display_native_fake.dart';
import 'support/credential_terminal_fixture.dart';
import 'support/vault_semantic_finders.dart';

import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/retirement_fakes.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/features/wallet/screens/account_avatar_picker.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/features/wallet/native/account_avatar_client.dart';

import 'support/account_avatar_fakes.dart';

import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/retirement_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/vault_controller.dart';

import 'support/custody_fakes.dart';
import 'support/address_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/passphrase_fakes.dart';

final class RecordingAccountDisplayNameStore
    implements AccountDisplayNameClient {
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

final class UncertainRetirementService implements RetirementClient {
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
  late MemoryAvatarStore avatars;
  late UncertainRetirementService retirement;
  late PassphraseFake passphrase;
  late RecordingSessionStates walletSelections;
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
    avatars = MemoryAvatarStore();
    retirement = UncertainRetirementService();
    passphrase = PassphraseFake();
    walletSelections = vault.sessions;
    installAccountDisplayNativeFake(
      name: () => passphrase.selected == WalletContextKind.passphrase
          ? 'Valiant Pioneer'
          : 'Moonlit Envoy',
    );
    app = AppController(
      signer,
      passphraseService: passphrase..sessions = vault.sessions,
      vaultService: vault,

      retirementService: retirement,
      networkService: RemovalNetworkService(),
      accountService: RecordingAccountService(),
      accountDisplayNameStore: names,
      accountAvatarStore: avatars,
      addressService: RecordingAddressService(),
      sharedSpendService: RecordingSharedSpendService(),
    );
  });

  tearDown(() async {
    app.dispose();
    signer.dispose();
    await walletSelections.close();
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
    'initial Home does not publish fallback before name and avatar reads',
    () async {
      final name = Completer<AccountDisplayName?>();
      final avatar = Completer<AccountAvatar?>();
      names.onLoad = () => name.future;
      avatars.onLoad = () => avatar.future;
      final opening = app.refreshInventory();
      await settleUntil(() => names.loads == 1);
      expect(app.hasViewingContext, isTrue);
      expect(app.homeAccountLabel, isNull);
      name.complete(AccountDisplayName.fromLocalInput('Main'));
      await Future<void>.delayed(Duration.zero);
      expect(app.homeAccountLabel, 'Main');
      expect(app.homeAvatarReady, isFalse);
      avatar.complete(AccountAvatar.profile03);
      await opening;
      expect(app.homeAccountLabel, 'Main');
      expect(app.accountAvatar, AccountAvatar.profile03);
    },
  );

  test(
    'same-wallet refresh retains confirmed Home name and image while pending',
    () async {
      avatars.stored = AccountAvatar.profile03;
      await app.refreshInventory();
      final next = Completer<AccountDisplayName?>();
      names.onLoad = () => next.future;
      final refresh = app.refreshAccountName();
      await settleUntil(() => names.loads == 2);
      expect(app.homeAccountLabel, 'Main');
      expect(app.accountAvatar, AccountAvatar.profile03);
      next.complete(AccountDisplayName.fromLocalInput('Renamed'));
      await refresh;
      expect(app.homeAccountLabel, 'Renamed');
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets('Home paints only settled identity in ${brightness.name}', (
      tester,
    ) async {
      final name = Completer<AccountDisplayName?>();
      final avatar = Completer<AccountAvatar?>();
      names.onLoad = () => name.future;
      avatars.onLoad = () => avatar.future;
      final opening = app.refreshInventory();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(brightness),
          home: AnimatedBuilder(
            animation: app,
            builder: (context, _) =>
                Scaffold(body: HomeScreen(controller: app)),
          ),
        ),
      );
      await tester.runAsync(() => settleUntil(() => names.loads == 1));
      await tester.pump();
      expect(find.text('Account 0'), findsNothing);
      expect(find.byType(AccountAvatarImage), findsNothing);
      expect(vaultControl(VaultSemanticIds.settingsEntry), findsOneWidget);
      name.complete(AccountDisplayName.fromLocalInput('Main'));
      await tester.runAsync(() => opening);
      await tester.pumpAndSettle();
      expect(find.text('Main'), findsOneWidget);
      expect(find.byType(AccountAvatarImage), findsNothing);
      avatar.complete(AccountAvatar.profile03);
      await tester.pumpAndSettle();
      await opening;
      expect(
        tester
            .widget<AccountAvatarImage>(find.byType(AccountAvatarImage))
            .avatar,
        AccountAvatar.profile03,
      );
      final pending = Completer<AccountDisplayName?>();
      names.onLoad = () => pending.future;
      final refresh = app.refreshAccountName();
      await tester.pump();
      expect(find.text('Main'), findsOneWidget);
      expect(
        tester
            .widget<AccountAvatarImage>(find.byType(AccountAvatarImage))
            .avatar,
        AccountAvatar.profile03,
      );
      pending.complete(AccountDisplayName.fromLocalInput('Renamed'));
      await tester.pumpAndSettle();
      await refresh;
      expect(find.text('Renamed'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  test(
    'verified locked inventory loads authoritative presentation labels',
    () async {
      expect(app.accountNameAvailable, isFalse);
      expect(app.accountDisplayName, AccountDisplayName.defaultAccount0);
      expect(app.homeAccountLabel, isNull);

      await app.refreshInventory();

      expect(app.hasLockedVault, isTrue);
      expect(app.accountNameAvailable, isTrue);
      expect(app.accountDisplayName.customLabel, 'Main');
      expect(app.homeAccountLabel, 'Main');
      expect(app.signingAccountLabel, 'Main');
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
      walletSelections.retire(1);
      pending.complete(AccountDisplayName.fromLocalInput('Old vault'));
      await refreshing;

      expect(app.accountNames.value.customLabel, isNull);
      expect(app.accountNameAvailable, isFalse);
      expect(app.accountDisplayName, AccountDisplayName.defaultAccount0);
      expect(app.homeAccountLabel, isNull);
      expect(app.hasHomePresentation, isFalse);
      expect(app.hasViewingContext, isFalse);
    },
  );

  test(
    'actual background clears Home identity until fresh opened proof',
    () async {
      await app.refreshInventory();
      expect(app.homeAccountLabel, 'Main');

      vault.onEntry = () async => VaultEntryOpened(lockedInventory());
      app.onLifecycle(AppLifecycleState.paused);
      walletSelections.retire(1);

      expect(app.homeAccountLabel, isNull);
      expect(app.hasHomePresentation, isFalse);
      expect(app.hasViewingContext, isFalse);

      app.onLifecycle(AppLifecycleState.resumed);
      await settleUntil(
        () => app.stage == AppStage.shell && app.hasViewingContext,
      );

      expect(app.homeAccountLabel, 'Main');
      expect(app.hasHomePresentation, isTrue);
      expect(app.homeAccessUnavailable, isFalse);
      expect(app.hasViewingContext, isTrue);
      expect(vault.walletLocks, 0);
      expect(vault.authenticatedInspections, 2);
    },
  );

  test(
    'fresh opened wallet name failure uses fallback without old identity',
    () async {
      await app.refreshInventory();
      names.onLoad = () =>
          Future.error(const NativeFailure('presentation_unavailable'));

      vault.onEntry = () async => VaultEntryOpened(lockedInventory());
      walletSelections.retire(1);
      expect(app.homeAccountLabel, isNull);
      app.onLifecycle(AppLifecycleState.resumed);
      await settleUntil(
        () => app.stage == AppStage.shell && !app.inventoryBusy,
      );

      expect(app.hasViewingContext, isTrue);
      expect(app.hasHomePresentation, isTrue);
      expect(app.homeAccessUnavailable, isFalse);
      expect(app.homeAccountLabel, 'Account 0');
    },
  );

  for (final returnBeforeOldRead in [false, true]) {
    test('inactive foreground observation retries after drain '
        '(resume before old result: $returnBeforeOldRead)', () async {
      await app.refreshInventory();
      final oldRead = Completer<VaultInventory>();
      final freshRead = Completer<VaultInventory>();
      vault.onInventory = () =>
          vault.inspections == 2 ? oldRead.future : freshRead.future;
      vault.onEntry = () async => VaultEntryOpened(lockedInventory());

      walletSelections.retire(1);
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

      expect(app.homeAccountLabel, isNull);
      expect(app.hasHomePresentation, isFalse);
      expect(app.hasViewingContext, isFalse);
      expect(
        vault.authenticatedInspections,
        1,
        reason: 'The initial ready wallet still has one native entry proof',
      );

      freshRead.complete(lockedInventory());
      await settleUntil(() => app.hasViewingContext && !app.inventoryBusy);
      expect(app.homeAccountLabel, 'Main');
      expect(app.homeAccessUnavailable, isFalse);
      expect(vault.inspections, 3);
      expect(vault.authenticatedInspections, 2);
    });
  }

  test(
    'fresh name failure after interrupted entry uses the new wallet fallback',
    () async {
      await app.refreshInventory();
      final oldRead = Completer<VaultInventory>();
      vault.onInventory = () async =>
          vault.inspections == 2 ? await oldRead.future : lockedInventory();
      vault.onEntry = () async => VaultEntryOpened(lockedInventory());
      walletSelections.retire(1);
      app.onLifecycle(AppLifecycleState.resumed);
      await settleUntil(() => vault.inspections == 2);
      app.onLifecycle(AppLifecycleState.inactive);
      names.onLoad = () =>
          Future.error(const NativeFailure('presentation_unavailable'));
      oldRead.complete(lockedInventory());
      app.onLifecycle(AppLifecycleState.resumed);
      await settleUntil(() => vault.inspections == 3 && !app.inventoryBusy);
      expect(app.stage, AppStage.shell);
      expect(app.hasViewingContext, isTrue);
      expect(app.homeAccessUnavailable, isFalse);
      expect(app.homeAccountLabel, 'Account 0');
      expect(app.busy, isFalse);
    },
  );

  test('background does not retain the closed passphrase identity', () async {
    await app.refreshInventory();
    await app.openPassphraseWallet();
    expect(app.hasPassphraseWallet, isTrue);
    expect(app.homeAccountLabel, 'Account 0');
    expect(app.homeShowsPassphraseBadge, isTrue);
    vault.onEntry = () async => VaultEntryOpened(lockedInventory());

    walletSelections.retire(1);
    expect(app.homeAccountLabel, isNull);
    expect(app.hasHomePresentation, isFalse);
    // The native hidden session ends on real background, unlike an OS prompt.
    passphrase.selected = WalletContextKind.base;
    app.onLifecycle(AppLifecycleState.resumed);
    await settleUntil(
      () => app.stage == AppStage.shell && app.hasViewingContext,
    );
    expect(app.hasPassphraseWallet, isFalse);
    expect(app.homeAccountLabel, 'Main');
  });

  test('unknown write outcome retains Home paint but requires a fresh Settings read', () async {
    await app.refreshInventory();
    expect(app.accountNameAvailable, isTrue);

    names.onSave = (name) async {
      names.stored = name;
      throw const NativeFailure('presentation_unavailable');
    };
    await expectLater(
      app.accountNames.saveLocalInput('Native may apply'),
      throwsA(isA<NativeFailure>()),
    );

    expect(app.accountNames.value.customLabel, 'Main');
    expect(app.accountNameAvailable, isFalse);
    expect(app.homeAccountLabel, 'Main');
    expect(app.homeAvatarReady, isTrue);

    names.onSave = null;
    await app.refreshAccountName();
    expect(app.accountNameAvailable, isTrue);
    expect(app.accountDisplayName.customLabel, 'Native may apply');
  });

  test(
    'inventory failure stops presenting a previously verified alias',
    () async {
      await app.refreshInventory();
      vault.onInventory = () =>
          Future.error(const NativeFailure('vault_inventory_unavailable'));

      await app.refreshInventory();

      expect(app.stage, AppStage.storageBlocked);
      expect(app.accountNameAvailable, isFalse);
      expect(app.homeAccountLabel, isNull);
    },
  );

  test('successful writes update the authoritative public labels', () async {
    await app.refreshInventory();

    await app.accountNames.saveLocalInput('Signing');

    expect(app.accountNameAvailable, isTrue);
    expect(app.homeAccountLabel, 'Signing');
    expect(app.signingAccountLabel, 'Signing');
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
      expect(app.homeAccountLabel, 'Main');
      expect(vault.inspections, 1);
      expect(names.loads, 2);
    },
  );

  test(
    'guide retirement cancellation restores the confirmed Home identity',
    () async {
      avatars.stored = AccountAvatar.profile03;
      await app.refreshInventory();
      app.openRecoveryGuide();
      app.openRetirement();
      await app.closeRetirement();
      expect(app.stage, AppStage.recoveryGuide);
      await app.closeRecoveryGuide();
      expect(app.stage, AppStage.shell);
      expect(app.homeAccountLabel, 'Main');
      expect(app.homeAvatarReady, isTrue);
      expect(app.accountAvatar, AccountAvatar.profile03);
      expect(app.accountNameAvailable, isTrue);
      expect(vault.walletLocks, 0);
    },
  );

  test(
    'guide return retains identity until delayed presentation settles',
    () async {
      avatars.stored = AccountAvatar.profile03;
      await app.refreshInventory();
      app.openRecoveryGuide();
      app.openRetirement();
      await app.closeRetirement();
      final name = Completer<AccountDisplayName?>();
      names.onLoad = () => name.future;
      final closing = app.closeRecoveryGuide();
      await settleUntil(() => names.loads == 2);
      expect(app.homeAccountLabel, 'Main');
      expect(app.homeAvatarReady, isTrue);
      name.complete(AccountDisplayName.fromLocalInput('Main'));
      await closing;
    },
  );

  test(
    'failed same-wallet name reread keeps the confirmed Home name',
    () async {
      await app.refreshInventory();
      names.onLoad = () =>
          Future.error(const NativeFailure('presentation_unavailable'));
      await app.refreshAccountName();
      expect(app.accountNameAvailable, isFalse);
      expect(app.homeAccountLabel, 'Main');
    },
  );

  test(
    'same-wallet avatar refresh retains Home paint through read failure',
    () async {
      avatars.stored = AccountAvatar.profile03;
      await app.refreshInventory();
      final next = Completer<AccountAvatar?>();
      avatars.onLoad = () => next.future;
      final refresh = app.refreshAccountAvatar();
      await settleUntil(() => avatars.loads == 2);
      expect(app.homeAvatarReady, isTrue);
      expect(app.homeAvatar, AccountAvatar.profile03);
      next.completeError(const NativeFailure('avatar_unavailable'));
      await refresh;
      expect(app.accountAvatars.available, isFalse);
      expect(app.homeAvatarReady, isTrue);
      expect(app.homeAvatar, AccountAvatar.profile03);
      app.onLifecycle(AppLifecycleState.paused);
      expect(app.homeAvatarReady, isFalse);
      expect(app.homeAvatar, isNull);
    },
  );

  test(
    'cancelled native context entry preserves the base image during reread',
    () async {
      avatars.stored = AccountAvatar.profile03;
      await app.refreshInventory();
      final image = Completer<AccountAvatar?>();
      avatars.onLoad = () => image.future;
      passphrase.onLaunch = () async {
        app.onLifecycle(AppLifecycleState.paused);
        app.onLifecycle(AppLifecycleState.resumed);
        return PassphraseOutcome.cancelled;
      };
      final returning = app.openPassphraseWallet();
      await settleUntil(() => avatars.loads == 2);
      try {
        expect(app.hasPassphraseWallet, isFalse);
        expect(app.homeAccountLabel, 'Main');
        expect(app.homeAvatarReady, isTrue);
        expect(app.homeAvatar, AccountAvatar.profile03);
      } finally {
        image.complete(AccountAvatar.profile03);
        await returning;
      }
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets(
      'failed initial image read settles the default Home avatar ${brightness.name}',
      (tester) async {
        avatars.onLoad = () =>
            Future.error(const NativeFailure('avatar_unavailable'));
        await tester.runAsync(() => app.refreshInventory());
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(brightness),
            home: HomeScreen(controller: app),
          ),
        );
        await tester.pumpAndSettle();
        expect(app.accountAvatars.available, isFalse);
        expect(app.homeAvatarReady, isTrue);
        expect(find.byType(AccountAvatarImage), findsOneWidget);
        expect(
          tester
              .widget<AccountAvatarImage>(find.byType(AccountAvatarImage))
              .avatar,
          isNull,
        );
      },
    );
  }

  test('VaultApp accepts an injected account display-name store', () {
    final widget = VaultApp(
      credentialClient: appCredentialClient(),
      passphraseService: PassphraseFake(sessions: vault.sessions),
      controller: signer,
      accountDisplayNameStore: names,
    );

    expect(widget.accountDisplayNameStore, same(names));
  });
}
