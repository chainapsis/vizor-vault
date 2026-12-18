import 'support/wallet_display_lookup_fake.dart';

import 'package:vizor_vault/core/copy/vault_copy.dart';

import 'dart:async';

import 'package:flutter/services.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/vault_controller.dart';

import 'support/address_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/account_name_fakes.dart' show EditorStore;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppController app;
  late VaultController signer;
  late PassphraseFake passphrase;
  late MemoryVaultService vault;
  late EditorStore names;
  late RecordingAccountService accounts;
  var disposed = false;
  setUp(() {
    disposed = false;
    passphrase = PassphraseFake();
    names = EditorStore();
    accounts = RecordingAccountService();
    signer = VaultController(CustodyObservationNative());
    vault = MemoryVaultService(
      state: VaultState.locked,
      profile: 'android-strongbox',
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.keplr.vizor.vault/native'),
          (call) async => switch (call.method) {
            'appVersion' => {
              'version': 1,
              'name': 'Fixture',
              'build': '1',
              'supportedNetworkUpgrade': 'Test',
            },
            'securityLogRead' => {
              'version': 1,
              'session': '0100000000000000',
              'events': [],
            },
            'walletSelectionSession' => {
              'version': 1,
              'session': '0100000000000000',
            },
            'selectedWalletSummary' => {'version': 2, 'number': 1, 'count': 1},
            'selectedWalletDisplayIdentity' => DisplayProjectionFixture(
              shortId: 'ABCD EF01',
              avatar: 3,
              name: passphrase.selected == WalletContextKind.passphrase
                  ? 'Valiant Pioneer'
                  : 'Moonlit Envoy',
            ).wire,
            _ => throw MissingPluginException(call.method),
          },
        );
    app = AppController(
      signer,
      vaultService: vault,

      passphraseService: passphrase..sessions = vault.sessions,
      accountService: accounts,
      addressService: RecordingAddressService(),
      sharedSpendService: RecordingSharedSpendService(),
      accountDisplayNameStore: names,
    );
  });
  tearDown(() {
    if (!disposed) app.dispose();
    signer.dispose();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.keplr.vizor.vault/native'),
          null,
        );
  });

  for (final hidden in [false, true]) {
    test('Settings prepares independent reads for hidden=$hidden', () async {
      await app.refreshInventory();
      if (hidden) await app.openPassphraseWallet();
      expect(app.hasPassphraseWallet, hidden);
      final session = app.securityLogSession;
      final unlock = Completer<VaultUnlockSettings>();
      vault.onReadUnlockSettings = () => unlock.future;
      final opening = app.openSettings();
      expect(vault.unlockSettingsReads, 1);
      expect(vault.signingSettingsReads, hidden ? 0 : 1);
      expect(app.settingsPresentation, isNull);
      unlock.complete(vault.unlockSettings);
      await opening;

      final presentation = app.settingsPresentation!;
      expect(presentation.unlock, same(vault.unlockSettings));
      expect(
        presentation.signing,
        hidden ? isNull : same(vault.signingSettings),
      );
      expect(presentation.version?.name, 'Fixture');
      expect(presentation.securityLogSession, session);
      expect(presentation.securityEvents, isEmpty);
    });
  }

  test('closing a hidden vault discards its pending Settings entry', () async {
    await app.refreshInventory();
    await app.openPassphraseWallet();
    expect(app.hasPassphraseWallet, isTrue);
    final unlock = Completer<VaultUnlockSettings>();
    vault.onReadUnlockSettings = () => unlock.future;
    final opening = app.openSettings();
    expect(vault.unlockSettingsReads, 1);
    await app.closePassphraseWallet();
    expect(app.hasPassphraseWallet, isFalse);
    unlock.complete(vault.unlockSettings);
    await opening;
    expect(app.section, AppSection.home);
    expect(app.settingsPresentation, isNull);
    expect(vault.signingSettingsReads, 0);
  });

  test('failed unlock metadata leaves signing settings available', () async {
    await app.refreshInventory();
    vault.onReadUnlockSettings = () async =>
        throw const NativeFailure('vault_unavailable');
    await app.openSettings();
    final presentation = app.settingsPresentation!;
    expect(presentation.unlock, isNull);
    expect(presentation.signing, same(vault.signingSettings));
  });

  test('opening and closing preserve account zero and require no Dart credential read', () async {
    await app.refreshInventory();
    expect(app.canManagePassphraseWallet, isTrue);
    final protectedReads = vault.authenticatedInspections;
    await app.openPassphraseWallet();
    expect(app.hasPassphraseWallet, isTrue);
    expect(app.homeAccountLabel, 'Account 0');
    expect(app.homeShowsPassphraseBadge, isTrue);
    expect(app.accountNameAvailable, isFalse);
    expect(passphrase.launches.single, matches(RegExp(r'^[a-f0-9]{64}$')));
    await app.openPassphraseWallet();
    expect(passphrase.launches, hasLength(1));
    await app.closePassphraseWallet();
    expect(app.hasPassphraseWallet, isFalse);
    expect(app.homeShowsPassphraseBadge, isFalse);
    expect(app.homeAccountLabel, 'Account 0');
    expect(passphrase.closures, hasLength(1));
    expect(app.returnVaultName, isNull);
    expect(vault.authenticatedInspections, protectedReads);
  });

  test('hidden wallet labels never reuse the base alias', () async {
    names.stored = AccountDisplayName.fromLocalInput('Daily spending');
    await app.refreshInventory();
    expect(app.homeAccountLabel, 'Daily spending');
    expect(app.homeShowsPassphraseBadge, isFalse);
    await app.openPassphraseWallet();
    expect(app.accountDisplayName.customLabel, 'Valiant Pioneer');
    expect(app.homeAccountLabel, 'Account 0');
    expect(app.signingAccountLabel, 'Valiant Pioneer');
    expect(app.returnVaultName, 'Daily spending');
    expect(app.homeShowsPassphraseBadge, isTrue);
    await app.closePassphraseWallet();
    expect(app.homeAccountLabel, 'Daily spending');
    expect(app.homeShowsPassphraseBadge, isFalse);
    expect(vault.authenticatedInspections, 1);
  });

  test(
    'hidden wallet cannot enter removal or turn STALE into a storage fault',
    () async {
      await app.refreshInventory();
      expect(app.canOpenRetirement, isTrue);
      await app.openPassphraseWallet();
      expect(app.canOpenRetirement, isFalse);
      app.openRetirement();
      await app.launchRetirement();
      expect(app.stage, AppStage.shell);
      expect(app.custodyFault, isNull);
      await app.closePassphraseWallet();
      expect(app.canOpenRetirement, isTrue);
    },
  );

  test('pending native input blocks routes, duplicate opens and inventory inspection', () async {
    await app.refreshInventory();
    final pending = Completer<PassphraseOutcome>();
    passphrase.onLaunch = () => pending.future;
    final opening = app.openPassphraseWallet();
    await Future<void>.delayed(Duration.zero);
    final reads = vault.inspections;
    await app.openPassphraseWallet();
    await app.refreshInventory();
    await app.openRequestReview();
    app.openPhraseView();
    expect(app.busy, isTrue);
    expect(app.stage, AppStage.shell);
    expect(vault.inspections, reads);
    expect(passphrase.launches, hasLength(1));
    pending.complete(PassphraseOutcome.cancelled);
    await opening;
    expect(app.busy, isFalse);
    expect(app.hasPassphraseWallet, isFalse);
  });

  test('owned native credential inactivity waits for active return without extra auth', () async {
    await app.refreshInventory();
    final pending = Completer<PassphraseOutcome>();
    passphrase.onLaunch = () => pending.future;
    final opening = app.openPassphraseWallet();
    await Future<void>.delayed(Duration.zero);
    app.setActive(false);
    passphrase.selected = WalletContextKind.passphrase;
    pending.complete(PassphraseOutcome.opened);
    await Future<void>.delayed(Duration.zero);
    expect(app.passphraseBusy, isTrue);
    app.setActive(true);
    await opening;
    expect(app.hasPassphraseWallet, isTrue);
    expect(vault.authenticatedInspections, 1);
  });

  test(
    'native closure is reflected after a foreground context refresh',
    () async {
      await app.refreshInventory();
      await app.openPassphraseWallet();
      expect(app.passphraseMessage, isNull);
      app.setActive(false);
      // The platform owns actual lifecycle close/drain. This fake supplies its
      // terminal native selection; Dart never derives or retains a viewing key.
      passphrase.selected = WalletContextKind.base;
      app.setActive(true);
      await Future<void>.delayed(Duration.zero);
      await app.refreshInventory();
      expect(app.hasPassphraseWallet, isFalse);
      expect(app.passphraseMessage, isNull);
      expect(vault.authenticatedInspections, 1);
    },
  );

  test(
    'a deliberate cancelled opening stays quiet after a base-context check',
    () async {
      await app.refreshInventory();
      passphrase.onLaunch = () =>
          Future.error(const NativeFailure('vault_denied'));
      await app.openPassphraseWallet();
      expect(app.hasPassphraseWallet, isFalse);
      expect(AppCopy.optional(app.passphraseMessage), isNull);
      await app.refreshInventory();
      expect(AppCopy.optional(app.passphraseMessage), isNull);
    },
  );

  test(
    'ambiguous launch requires exact cancellation and blocks further custody',
    () async {
      await app.refreshInventory();
      passphrase.onLaunch = () =>
          Future.error(const NativeFailure('invalid_passphrase_result'));
      await app.openPassphraseWallet();
      expect(passphrase.cancellations, passphrase.launches);
      expect(app.stage, AppStage.storageBlocked);
      expect(app.canManagePassphraseWallet, isFalse);
    },
  );

  test(
    'a busy close refusal leaves no fault and the close can be retried',
    () async {
      await app.refreshInventory();
      await app.openPassphraseWallet();
      passphrase.onClose = () =>
          Future.error(const NativeFailure('vault_busy'));
      await app.closePassphraseWallet();
      expect(app.stage, AppStage.shell);
      expect(app.custodyFault, isNull);
      expect(app.busy, isFalse);
      expect(app.hasPassphraseWallet, isTrue);
      expect(app.hasViewingContext, isTrue);
      expect(app.homeWalletName, 'Valiant Pioneer');
      expect(app.canManagePassphraseWallet, isTrue);
      expect(
        AppCopy.optional(app.passphraseMessage),
        'The wallet could not be changed. Try again.',
      );

      passphrase.onClose = null;
      await app.closePassphraseWallet();
      expect(passphrase.closures, hasLength(2));
      expect(app.hasPassphraseWallet, isFalse);
      expect(app.stage, AppStage.shell);
      expect(app.homeWalletName, 'Moonlit Envoy');
      expect(app.passphraseMessage, isNull);
    },
  );

  test(
    'ambiguous global close cannot be retried against a replacement',
    () async {
      await app.refreshInventory();
      await app.openPassphraseWallet();
      passphrase.onClose = () =>
          Future.error(const NativeFailure('vault_storage'));
      await app.closePassphraseWallet();
      expect(passphrase.closures, hasLength(1));
      expect(passphrase.cancellations, isEmpty);
      expect(app.stage, AppStage.storageBlocked);
    },
  );

  test('dispose cancels only the matching pending modal and ignores its late reply', () async {
    await app.refreshInventory();
    final pending = Completer<PassphraseOutcome>();
    passphrase.onLaunch = () => pending.future;
    final opening = app.openPassphraseWallet();
    await Future<void>.delayed(Duration.zero);
    app.dispose();
    disposed = true;
    pending.complete(PassphraseOutcome.opened);
    await opening;
    expect(passphrase.cancellations, passphrase.launches);
  });

  test(
    'background during account credential retires the hidden label',
    () async {
      await app.refreshInventory();
      await app.openPassphraseWallet();
      final pending = Completer<AccountDisplay>();
      accounts.onReveal = () => pending.future;
      app.openAccountReveal();
      app.acknowledgeAccount(true);
      final reveal = app.revealAccount();
      await Future<void>.delayed(Duration.zero);
      passphrase.selected = WalletContextKind.base;
      app.onLifecycle(AppLifecycleState.paused);
      final retainedHiddenLabel = app.hasPassphraseWallet;
      pending.completeError(const NativeFailure('vault_cancelled'));
      await reveal;
      expect(retainedHiddenLabel, isFalse);
    },
  );

  test('refused account read refreshes its native wallet context', () async {
    await app.refreshInventory();
    await app.openPassphraseWallet();
    accounts.onReveal = () async {
      passphrase.selected = WalletContextKind.base;
      throw const NativeFailure('vault_cancelled');
    };
    app.openAccountReveal();
    app.acknowledgeAccount(true);
    await app.revealAccount();
    expect(app.hasPassphraseWallet, isFalse);
    expect(app.hasViewingContext, isTrue);
    expect(app.stage, isNot(AppStage.storageBlocked));
  });

  test(
    'refused My address read refreshes context before another Home action',
    () async {
      await app.refreshInventory();
      await app.openPassphraseWallet();
      accounts.onReceiveAddressReveal = () async {
        passphrase.selected = WalletContextKind.base;
        throw const NativeFailure('vault_cancelled');
      };
      app.openReceiveAddress();
      for (var n = 0; n < 4; n++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(app.hasPassphraseWallet, isFalse);
      expect(app.hasViewingContext, isTrue);
      expect(app.stage, isNot(AppStage.storageBlocked));
      await app.closeAccountReveal();
      expect(app.stage, AppStage.shell);
    },
  );

  test('empty or unavailable storage never offers passphrase entry', () async {
    vault.state = VaultState.empty;
    vault.profile = null;
    await app.refreshInventory();
    expect(app.canManagePassphraseWallet, isFalse);
    await app.openPassphraseWallet();
    expect(passphrase.launches, isEmpty);
  });

  test(
    'unavailable context has no base label or review, address or account route',
    () async {
      passphrase.selected = WalletContextKind.unavailable;
      await app.refreshInventory();
      expect(app.hasLockedVault, isTrue);
      expect(app.hasViewingContext, isFalse);
      expect(app.homeAccountLabel, isNull);
      expect(app.signingAccountLabel, isNull);
      expect(app.canManagePassphraseWallet, isFalse);
      await app.openRequestReview();
      app.openAddressCheck();
      app.openAccountReveal();
      expect(app.stage, AppStage.shell);
      expect(app.requests.hasOwner, isFalse);
      passphrase.sessions.publish(selection: SessionSelection.open);
      await app.refreshInventory();
      expect(app.hasViewingContext, isFalse);
      expect(app.homeAccountLabel, isNull);
    },
  );

  test('cancelled outcome with a selected passphrase context is an ambiguous transition', () async {
    await app.refreshInventory();
    passphrase.onLaunch = () async {
      passphrase.selected = WalletContextKind.passphrase;
      return PassphraseOutcome.cancelled;
    };
    await app.openPassphraseWallet();
    expect(app.stage, AppStage.storageBlocked);
    expect(passphrase.cancellations, passphrase.launches);
    expect(
      AppCopy.optional(app.passphraseMessage),
      isNot('Opening cancelled.'),
    );
  });

  test('an old hidden snapshot cannot replace the native base snapshot after warm return', () async {
    await app.refreshInventory();
    await app.openPassphraseWallet();
    final stale = passphrase.sessions.current!;
    app.onLifecycle(AppLifecycleState.paused);
    passphrase.selected = WalletContextKind.base;
    app.onLifecycle(AppLifecycleState.resumed);
    await Future<void>.delayed(Duration.zero);
    expect(app.hasPassphraseWallet, isFalse);
    passphrase.sessions.events.add(stale);
    expect(app.hasViewingContext, isTrue);
    expect(app.homeAccountLabel, 'Account 0');
    expect(
      vault.authenticatedInspections,
      1,
      reason: 'The native grace snapshot retains the selected session without another credential',
    );
  });
}
