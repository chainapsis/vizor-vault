import 'support/receive_address_fixture.dart';
import 'support/wallet_display_lookup_fake.dart';

import 'package:vizor_vault/core/copy/vault_copy.dart';

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/native_support_diagnostic.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/vault_controller.dart';

import 'account_service_test.dart' show fixture;
import 'support/custody_fakes.dart';
import 'support/address_fakes.dart';
import 'support/passphrase_fakes.dart';

void main() {
  late VaultController signer;
  late MemoryVaultService vault;
  late RecordingAccountService account;
  late AppController app;
  var disposed = false;

  Completer<void>? hiddenFrame;
  setUp(() {
    disposed = false;

    hiddenFrame = null;
    signer = VaultController(CustodyObservationNative());
    vault = MemoryVaultService(
      state: VaultState.locked,
      profile: RecoveryProfile.androidStrongBox.wireId,
    );
    account = RecordingAccountService();
    account.onReveal = () async => AccountDisplay.fromNative(fixture());
    app = AppController(
      signer,
      passphraseService: PassphraseFake(sessions: vault.sessions),
      addressService: RecordingAddressService(),
      vaultService: vault,
      accountService: account,
      waitForHiddenFrame: () => hiddenFrame?.future ?? Future<void>.value(),
    );
  });
  tearDown(() async {
    if (hiddenFrame != null && !hiddenFrame!.isCompleted) {
      hiddenFrame!.complete();
    }
    if (!disposed) app.dispose();
    await Future<void>.delayed(Duration.zero);
    await account.privacy.close();
    signer.dispose();
  });
  Future<void> open() async {
    await app.refreshInventory();
    app.openAccountReveal();
    app.acknowledgeAccount(true);
  }

  for (final code in [
    'vault_unavailable',
    'vault_context_changed',
    'vault_screen_capture_active',
  ]) {
    test('transient account refusal stays retryable: $code', () async {
      account.onReveal = () => Future.error(NativeFailure(code));
      await open();
      await app.revealAccount();
      expect(app.accountMessage, AppMessage.accountRevealActive);
      expect(app.accountDisplay, isNull);
    });
  }

  for (final code in ['vault_cancelled', 'vault_denied']) {
    for (final diagnosed in [false, true]) {
      test(
        'account approval $code diagnosed=$diagnosed preserves its outcome',
        () async {
          final diagnostic = diagnosed
              ? NativeSupportDiagnostic.tryParse({
                  'version': 1,
                  'phase': 'protected-postcheck',
                  'reason': 'viewing-internal',
                })
              : null;
          if (diagnosed) expect(diagnostic, isNotNull);
          account.onReveal = () =>
              Future.error(NativeFailure(code, diagnostic: diagnostic));
          await open();
          await app.revealAccount();
          expect(app.accountDisplay, isNull);
          expect(app.accountAcknowledged, isFalse);
          expect(app.accountBusy, isFalse);
          expect(
            app.accountMessage,
            diagnosed ? AppMessage.accountRevealActive : null,
          );
          expect(app.hasViewingContext, isTrue);
        },
      );
    }
  }

  test(
    'only locked storage plus explicit acknowledgement can reveal',
    () async {
      vault.state = VaultState.empty;
      vault.profile = null;
      await app.refreshInventory();
      await app.begin();
      await app.inspectProtection();
      app.openAccountReveal();
      expect(app.stage, AppStage.protection);
      vault.state = VaultState.locked;
      vault.profile = RecoveryProfile.androidStrongBox.wireId;
      await app.refreshInventory();
      app.openAccountReveal();
      await app.revealAccount();
      expect(account.reveals, isEmpty);
      app.acknowledgeAccount(true);
      await app.revealAccount();
      expect(account.reveals.single, matches(RegExp(r'^[a-f0-9]{64}$')));
      expect(app.accountDisplay, isNotNull);
      await app.revealAccount();
      expect(account.reveals, hasLength(1));
    },
  );

  test(
    'viewing disclosure and exact close never trigger a storage reinspection',
    () async {
      await open();
      final observations = vault.inspections;
      final protectedReads = vault.authenticatedInspections;
      await app.revealAccount();
      expect(app.accountDisplay, isNotNull);
      await app.closeAccountReveal();
      expect(vault.inspections, observations);
      expect(vault.authenticatedInspections, protectedReads);
      expect(account.cancellations, account.reveals);
      expect(app.stage, AppStage.shell);
    },
  );

  test(
    'account reveal remains available with Experimental off or on',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const channel = MethodChannel('com.keplr.vizor.vault/native');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var enabled = false;
      final methods = <String>[];
      final summaryMethods = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'walletSelectionSession') {
          expect(call.arguments, {'version': 1});
          summaryMethods.add(call.method);
          return {'version': 1, 'session': '0100000000000000'};
        }
        if (call.method == 'selectedWalletSummary') {
          expect(call.arguments, {'version': 2, 'session': '0100000000000000'});
          summaryMethods.add(call.method);
          return {'version': 2, 'number': 1, 'count': 1};
        }
        if (call.method == 'selectedWalletDisplayIdentity') {
          summaryMethods.add(call.method);
          expect(call.arguments, {
            'version': 2,
            'session': '0100000000000000',
            'viewingGeneration': vault.sessions.current!.context.generation,
          });
          return DisplayProjectionFixture(
            shortId: 'A3B6 9B12',
            avatar: 6,
            name: 'Calm Owl',
          ).wire;
        }
        if (call.method == 'vaultAvatarRead') {
          expect(call.arguments, {'version': 1});
          return {
            'version': 2,
            'network': kSignerNetwork == 'mainnet' ? 0 : 1,
            'avatar': null,
            'session': '0100000000000000',
          };
        }
        methods.add(call.method);
        switch (call.method) {
          case 'oneTimeAddressVerificationRead':
            expect(call.arguments, {'version': 1});
          case 'oneTimeAddressVerificationSet':
            expect(
              (call.arguments as Map).keys,
              unorderedEquals(['version', 'enabled']),
            );
            enabled = (call.arguments as Map)['enabled'] as bool;
          default:
            fail(
              'Account disclosure must not request pairing capabilities or reconnect',
            );
        }
        return {'version': 1, 'enabled': enabled};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await app.refreshInventory();
      await app.oneTimeAddressVerification.load();
      final protectedReads = vault.authenticatedInspections;
      for (final value in [false, true, false]) {
        app.selectSection(AppSection.settings);
        await app.setOneTimeAddressVerification(value);
        expect(app.oneTimeAddressVerification.enabled, value);
        app.selectSection(AppSection.home);
        app.openAccountReveal();
        expect(app.stage, AppStage.accountReveal);
        expect(app.accountAcknowledged, isFalse);
        app.acknowledgeAccount(true);
        await app.revealAccount();
        expect(app.accountDisplay, isNotNull);
        await app.closeAccountReveal();
      }
      expect(account.reveals, hasLength(3));
      expect(account.reveals.toSet(), hasLength(3));
      expect(account.cancellations, account.reveals);
      expect(vault.authenticatedInspections, protectedReads);
      expect(summaryMethods, [
        'walletSelectionSession',
        'selectedWalletDisplayIdentity',
        'walletSelectionSession',
        'selectedWalletSummary',
      ]);
      expect(app.walletDisplayIdentity?.shortId, 'A3B6 9B12');
      expect(methods, [
        'oneTimeAddressVerificationRead',
        'oneTimeAddressVerificationSet',
        'oneTimeAddressVerificationSet',
      ]);
    },
  );

  test('every account QR reveal requires fresh consent', () async {
    await open();
    app.connectionIntroductionPending = true;
    await app.revealAccount();
    expect(app.accountDisplay, isNotNull);
    expect(app.connectionIntroductionPending, isTrue);
    app.accountPresentationShown(app.accountDisplayId!, app.accountDisplay!);
    expect(app.connectionIntroductionPending, isFalse);
    await app.closeAccountReveal();

    app.openAccountReveal();
    expect(app.accountAcknowledged, isFalse);
    await app.revealAccount();
    expect(account.reveals, hasLength(1));
    app.acknowledgeAccount(true);
    await app.revealAccount();
    expect(account.reveals, hasLength(2));
  });

  test(
    'closing during rotation cancels once and prevents a replacement',
    () async {
      await app.refreshInventory();
      final address = AccountDisplay.fromReceiveAddress({
        'ok': true,
        'kind': 'receiveAddress',
        'quantumSafe': quantumSafeHalfFixture(),
        'network': kSignerNetwork,
        'address':
            '${kSignerNetwork == 'mainnet' ? 'u1' : 'utest1'}${'a' * 76}',
        'frame': {'size': 21, 'modules': '1' * 441},
      });
      account.onReceiveAddressReveal = () async => address;
      app.openReceiveAddress();
      await Future<void>.delayed(Duration.zero);
      expect(app.accountDisplay, same(address));
      final id = account.receiveAddressReveals.single;
      expect(app.accountDisplayId, id);

      hiddenFrame = Completer<void>();
      final rotating = app.rotateReceiveAddress();
      expect(address.isClosed, isTrue);
      expect(app.accountDisplayId, isNull);
      final closing = app.closeAccountReveal();
      expect(app.closeAccountReveal(), same(closing));
      expect(account.cancellations, isEmpty);

      hiddenFrame!.complete();
      await Future.wait([rotating, closing]);
      expect(account.cancellations, [id]);
      expect(account.receiveAddressReveals, [id]);
      expect(app.accountDisplay, isNull);
      expect(app.accountBusy, isFalse);
      expect(app.stage, AppStage.shell);
    },
  );

  test(
    'a stale presentation cannot acknowledge a replacement account QR',
    () async {
      await open();
      await app.revealAccount();
      final first = app.accountDisplay!;
      final firstId = app.accountDisplayId!;
      await app.closeAccountReveal();
      app.openAccountReveal();
      app.acknowledgeAccount(true);
      app.connectionIntroductionPending = true;
      await app.revealAccount();
      final current = app.accountDisplay!;
      final currentId = app.accountDisplayId!;
      expect(currentId, isNot(firstId));

      app.accountPresentationShown(firstId, current);
      app.accountPresentationShown(currentId, first);
      expect(app.connectionIntroductionPending, isTrue);
      app.accountPresentationShown(currentId, current);
      expect(app.connectionIntroductionPending, isFalse);
      await app.closeAccountReveal();
      expect(account.cancellations, [firstId, currentId]);
    },
  );

  test('hide erases modules before frame acknowledgement and exact native cancellation', () async {
    await open();
    await app.revealAccount();
    final display = app.accountDisplay!;
    hiddenFrame = Completer<void>();
    final close = app.closeAccountReveal();
    expect(display.isClosed, isTrue);
    expect(app.accountDisplay, isNull);
    expect(account.cancellations, isEmpty);
    expect(app.accountBusy, isTrue);
    hiddenFrame!.complete();
    await close;
    expect(account.cancellations, account.reveals);
    expect(app.stage, AppStage.shell);
  });

  test(
    'late reveal after close cannot display or cancel a replacement owner',
    () async {
      await open();
      final old = Completer<AccountDisplay>();
      account.onReveal = () => old.future;
      final first = app.revealAccount();
      await Future<void>.delayed(Duration.zero);
      await app.closeAccountReveal();
      app.openAccountReveal();
      app.acknowledgeAccount(true);
      account.onReveal = () async => AccountDisplay.fromNative(fixture());
      await app.revealAccount();
      final replacement = app.accountDisplay;
      final stale = AccountDisplay.fromNative(fixture());
      old.complete(stale);
      await first;
      expect(stale.isClosed, isTrue);
      expect(app.accountDisplay, same(replacement));
      expect(account.cancellations, [account.reveals.first]);
      expect(account.reveals[0], isNot(account.reveals[1]));
      account.privacy.add(account.reveals.first);
      await Future<void>.delayed(Duration.zero);
      expect(app.accountDisplay, same(replacement));
      expect(replacement?.isClosed, isFalse);
    },
  );

  test(
    'native privacy signal immediately hides QR and awaits the hidden frame',
    () async {
      await open();
      await app.revealAccount();
      final display = app.accountDisplay!;
      hiddenFrame = Completer<void>();
      account.privacy.add(account.reveals.last);
      expect(display.isClosed, isTrue);
      expect(account.cancellations, isEmpty);
      account.privacy.add(account.reveals.last);
      hiddenFrame!.complete();
      await Future<void>.delayed(Duration.zero);
      expect(account.cancellations, account.reveals);
      expect(app.stage, AppStage.shell);
    },
  );

  test(
    'inactivity hides delivered QR; late authenticated data is erased',
    () async {
      await open();
      await app.revealAccount();
      final display = app.accountDisplay!;
      app.setActive(false);
      expect(display.isClosed, isTrue);
      await Future<void>.delayed(Duration.zero);
      app.setActive(true);
      await Future<void>.delayed(Duration.zero);
      await open();
      final result = Completer<AccountDisplay>();
      account.onReveal = () => result.future;
      final pending = app.revealAccount();
      await Future<void>.delayed(Duration.zero);
      app.setActive(false);
      final late = AccountDisplay.fromNative(fixture());
      result.complete(late);
      await Future<void>.delayed(Duration.zero);
      expect(app.accountDisplay, isNull);
      account.privacy.add(account.reveals.last);
      await pending;
      expect(late.isClosed, isTrue);
      expect(app.accountDisplay, isNull);
    },
  );

  test(
    'unmount cleanup waits for a replacement frame before acknowledging',
    () async {
      await open();
      await app.revealAccount();
      final display = app.accountDisplay!;
      hiddenFrame = Completer<void>();
      app.dispose();
      disposed = true;
      expect(display.isClosed, isTrue);
      expect(account.cancellations, isEmpty);
      hiddenFrame!.complete();
      await Future<void>.delayed(Duration.zero);
      expect(account.cancellations, account.reveals);
    },
  );

  test(
    'cleanup failure latches custody even when fresh inventory is locked',
    () async {
      await open();
      await app.revealAccount();
      account.onCancel = () =>
          Future.error(const NativeFailure('vault_storage'));
      await app.closeAccountReveal();
      expect(app.stage, AppStage.storageBlocked);
      await app.refreshInventory();
      app.openAccountReveal();
      expect(app.stage, AppStage.storageBlocked);
      expect(account.reveals, hasLength(1));
    },
  );

  test(
    'native expiry removes acknowledgement and requires fresh authentication',
    () async {
      await open();
      account.onReveal = () =>
          Future.error(const NativeFailure('vault_expired'));
      await app.revealAccount();
      expect(AppCopy.optional(app.accountMessage), contains('expired'));
      expect(app.accountAcknowledged, isFalse);
      expect(account.cancellations, account.reveals);
    },
  );

  testWidgets(
    'native timed expiry during disclosure preparation never publishes a QR',
    (tester) async {
      await tester.runAsync(open);
      final response = Completer<AccountDisplay>();
      account.onReveal = () => response.future;
      final pending = app.revealAccount();
      await tester.pump();
      await tester.pump(const Duration(seconds: 121));
      // Native owns the protected-work deadline before the display reply.
      // Dart consumes the native refusal instead of inferring a display timer.
      response.completeError(const NativeFailure('vault_expired'));
      await pending;
      expect(AppCopy.optional(app.accountMessage), contains('expired'));
      expect(account.cancellations, account.reveals);
      expect(app.accountDisplay, isNull);
    },
  );

  test('viewing disclosure completed while inactive waits for resumed presentation', () async {
    await open();
    final result = Completer<AccountDisplay>();
    account.onReveal = () => result.future;
    final pending = app.revealAccount();
    await Future<void>.delayed(Duration.zero);
    app.setActive(false);
    final display = AccountDisplay.fromNative(fixture());
    result.complete(display);
    await Future<void>.delayed(Duration.zero);
    expect(app.accountDisplay, isNull);
    expect(display.isClosed, isFalse);
    app.setActive(true);
    await pending;
    expect(app.accountDisplay, same(display));
    expect(app.stage, AppStage.accountReveal);
    expect(account.cancellations, isEmpty);
  });

  test(
    'covered account disclosure publishes on resume and closes on exit',
    () async {
      await open();
      final result = Completer<AccountDisplay>();
      account.onReveal = () => result.future;
      var published = false;
      app.addListener(() {
        if (app.accountDisplay != null) published = true;
      });
      final pending = app.revealAccount();
      await Future<void>.delayed(Duration.zero);
      app.setActive(false);
      final display = AccountDisplay.fromNative(fixture());
      result.complete(display);
      await Future<void>.delayed(Duration.zero);
      expect(display.isClosed, isFalse);

      app.setActive(true);
      await pending;
      expect(published, isTrue);
      expect(app.accountDisplay, same(display));
      expect(display.isClosed, isFalse);
      expect(account.cancellations, isEmpty);
      await app.closeAccountReveal();
      expect(display.isClosed, isTrue);
      expect(account.cancellations, account.reveals);
      expect(app.accountAcknowledged, isFalse);
      expect(app.accountBusy, isFalse);
    },
  );
}
