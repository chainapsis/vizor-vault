import 'support/wallet_display_lookup_fake.dart';

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';

import 'support/account_name_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  late PassphraseFake passphrase;
  late VaultController signer;
  late AppController app;
  Future<Object?> Function()? hiddenProjection;
  var hiddenReads = 0;
  var baseName = 'Moonlit Envoy';
  setUp(() {
    passphrase = PassphraseFake();
    signer = VaultController(CustodyObservationNative());
    hiddenReads = 0;
    baseName = 'Moonlit Envoy';
    hiddenProjection = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'walletSelectionSession':
              return {'version': 1, 'session': '0100000000000000'};
            case 'selectedWalletSummary':
              return {'version': 2, 'number': 1, 'count': 1};
            case 'selectedWalletDisplayIdentity':
              if (passphrase.selected == WalletContextKind.passphrase) {
                hiddenReads++;
                if (hiddenProjection != null) return await hiddenProjection!();
                return DisplayProjectionFixture(
                  shortId: 'ABCD EF01',
                  avatar: 3,
                  name: 'Valiant Pioneer',
                ).wire;
              }
              return DisplayProjectionFixture(
                shortId: '3BBB E910',
                avatar: 2,
                name: baseName,
              ).wire;
            default:
              throw MissingPluginException(call.method);
          }
        });
  });
  void create({String? alias}) {
    app = AppController(
      signer,
      vaultService: MemoryVaultService(
        sessions: passphrase.sessions,
        state: VaultState.locked,
        profile: 'android-strongbox',
      ),
      passphraseService: passphrase,
      accountDisplayNameStore: EditorStore()
        ..stored = alias == null
            ? null
            : AccountDisplayName.fromStoredName(alias),
    );
  }

  tearDown(() {
    app.dispose();
    signer.dispose();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });
  for (final delayed in [false, true]) {
    testWidgets('hidden opening requires its current name, delayed=$delayed', (
      tester,
    ) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final projection = Completer<Map<String, Object>>();
      hiddenProjection = () async {
        if (delayed) return projection.future;
        throw PlatformException(code: 'vault_inactive');
      };
      create();
      await app.refreshInventory();
      final opening = app.openPassphraseWallet();
      await tester.pump();
      if (delayed) {
        expect(hiddenReads, greaterThan(0));
        expect(app.hasViewingContext, isFalse);
        expect(app.canOpenAccountReveal, isFalse);
        app.openAccountReveal();
        expect(app.stage, AppStage.shell);
        expect(app.walletDisplayIdentity, isNull);
        projection.complete(
          DisplayProjectionFixture(
            shortId: 'ABCD EF01',
            avatar: 3,
            name: 'Valiant Pioneer',
          ).wire,
        );
        await opening;
        await tester.pump();
        expect(app.hasViewingContext, isTrue);
        expect(app.homeWalletName, 'Valiant Pioneer');
        expect(app.returnVaultName, 'Moonlit Envoy');
        await app.closePassphraseWallet();
        expect(app.returnVaultName, isNull);
      } else {
        await opening;
        expect(hiddenReads, 2, reason: 'one retry precedes refusal');
        expect(passphrase.closures, hasLength(1));
        expect(app.hasPassphraseWallet, isFalse);
        expect(app.returnVaultName, isNull);
        expect(app.homeWalletName, 'Moonlit Envoy');
      }
    });
  }
  test('a failed hidden projection retries the same live context', () async {
    hiddenProjection = () async {
      if (hiddenReads == 1) throw PlatformException(code: 'vault_inactive');
      return DisplayProjectionFixture(
        shortId: 'ABCD EF01',
        avatar: 3,
        name: 'Valiant Pioneer',
      ).wire;
    };
    create();
    await app.refreshInventory();
    await app.openPassphraseWallet();
    expect(hiddenReads, 2);
    expect(passphrase.closures, isEmpty);
    expect(app.hasViewingContext, isTrue);
    expect(app.homeWalletName, 'Valiant Pioneer');
  });
  test(
    'an unavailable restored hidden projection closes and reloads the base',
    () async {
      passphrase.selected = WalletContextKind.passphrase;
      hiddenProjection = () =>
          Future.error(PlatformException(code: 'vault_inactive'));
      create();
      await app.refreshInventory();
      expect(hiddenReads, 2);
      expect(passphrase.closures, hasLength(1));
      expect(app.hasPassphraseWallet, isFalse);
      expect(app.homeWalletName, 'Moonlit Envoy');
    },
  );
  test(
    'failed unnamed hidden cleanup leaves all reveal admission closed',
    () async {
      hiddenProjection = () =>
          Future.error(PlatformException(code: 'vault_inactive'));
      passphrase.onClose = () =>
          Future.error(const NativeFailure('vault_storage'));
      create();
      await app.refreshInventory();
      await app.openPassphraseWallet();
      expect(app.hasViewingContext, isFalse);
      expect(app.canOpenAccountReveal, isFalse);
      expect(app.stage, AppStage.storageBlocked);
    },
  );
  test(
    'a busy unnamed hidden close stays unpainted and retries without a fault',
    () async {
      passphrase.selected = WalletContextKind.passphrase;
      hiddenProjection = () =>
          Future.error(PlatformException(code: 'vault_inactive'));
      passphrase.onClose = () =>
          Future.error(const NativeFailure('vault_busy'));
      create();
      await app.refreshInventory();
      expect(passphrase.closures, hasLength(1));
      expect(app.stage, AppStage.shell);
      expect(app.hasPassphraseWallet, isTrue);
      expect(app.hasViewingContext, isFalse);
      expect(app.canOpenAccountReveal, isFalse);
      expect(app.passphraseMessage, AppMessage.walletChangeBusy);

      passphrase.onClose = null;
      await app.refreshInventory();
      expect(passphrase.closures, hasLength(2));
      expect(app.hasPassphraseWallet, isFalse);
      expect(app.homeWalletName, 'Moonlit Envoy');
    },
  );
  testWidgets(
    'a stalled hidden projection times out both attempts before closing',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final stalled = Completer<Object?>();
      hiddenProjection = () => stalled.future;
      create();
      await app.refreshInventory();
      final opening = app.openPassphraseWallet();
      await tester.pump();
      expect(app.hasViewingContext, isFalse);
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 5));
      expect(passphrase.closures, hasLength(1));
      await opening;
      expect(app.hasPassphraseWallet, isFalse);
      expect(app.homeWalletName, 'Moonlit Envoy');
      stalled.complete(
        DisplayProjectionFixture(
          shortId: 'ABCD EF01',
          avatar: 3,
          name: 'Valiant Pioneer',
        ).wire,
      );
      await tester.pump();
      expect(app.homeWalletName, 'Moonlit Envoy');
    },
  );
  test('custom Account 0 remains a real home and return name', () async {
    baseName = 'Account 0';
    create(alias: baseName);
    await app.refreshInventory();
    expect(app.accountNames.value.isDefault, isFalse);
    expect(app.homeWalletName, 'Account 0');
    await app.openPassphraseWallet();
    expect(app.returnVaultName, 'Account 0');
    await app.closePassphraseWallet();
    expect(app.returnVaultName, isNull);
  });
}
