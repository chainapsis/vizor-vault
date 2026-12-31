import 'support/wallet_display_lookup_fake.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/copy/app_copy.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/copy/model_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/design/widgets/vault_toast_notice.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';
import 'package:vizor_vault/core/native/native_support_diagnostic.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/address_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/vault_semantic_finders.dart';
import 'support/account_name_fakes.dart';
import 'support/account_avatar_fakes.dart';
import 'support/app_appearance_fake.dart';

import 'package:vizor_vault/features/settings/native/security_log_client.dart';

import 'package:vizor_vault/features/settings/native/app_appearance_client.dart';

import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';

Future<
  ({AppController app, PassphraseFake passphrase, MemoryVaultService vault})
>
mountSettings(
  WidgetTester tester, {
  GlobalKey? captureKey,
  bool readyProfile = false,
  String? profileName = 'Public vault',
  bool usesPassword = false,
  Brightness brightness = Brightness.light,
  ConnectionStateController? connections,
  AppAppearanceClient? appearanceService,
  SecurityLogClient? securityLogService,
  Future<Object?> Function(MethodCall)? native,
}) async {
  final passphrase = PassphraseFake();
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    PlatformCapabilityClient.channel,
    (call) async {
      if (call.method == 'recommendedToastTimeout') {
        return {'version': 1, 'milliseconds': 4000};
      }
      if (native != null) return await native(call);
      return switch (call.method) {
        'walletSelectionSession' => {
          'version': 1,
          'session': WalletSelectionController.latest ?? '0100000000000000',
        },
        'selectedWalletSummary' => {'version': 2, 'number': 1, 'count': 1},
        'selectedWalletDisplayIdentity' => DisplayProjectionFixture(
          shortId: 'ABCD EF01',
          avatar: 3,
          name: passphrase.selected == WalletContextKind.passphrase
              ? 'Valiant Pioneer'
              : profileName ?? 'Moonlit Envoy',
        ).wire,
        _ => throw MissingPluginException(call.method),
      };
    },
  );
  addTearDown(() {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      PlatformCapabilityClient.channel,
      null,
    );
  });
  final signer = VaultController(CustodyObservationNative());
  final vault = MemoryVaultService(
    state: VaultState.locked,
    profile: 'android-strongbox',
  );
  vault.unlockSettings = VaultUnlockSettings(
    usesPassword: usesPassword,
    biometricName: 'Biometrics',
    biometricEnabled: false,
    biometricAvailable: true,
  );
  final app = AppController(
    signer,
    appearanceService: appearanceService ?? MemoryAppAppearance(),
    securityLogService: securityLogService,
    passphraseService: passphrase..sessions = vault.sessions,
    vaultService: vault,
    connections: connections,

    accountService: RecordingAccountService(),
    addressService: RecordingAddressService(),
    sharedSpendService: RecordingSharedSpendService(),
    accountDisplayNameStore: readyProfile
        ? (EditorStore()
            ..stored = profileName == null
                ? AccountDisplayName.defaultAccount0
                : AccountDisplayName.fromLocalInput(profileName))
        : null,
    accountAvatarStore: readyProfile ? MemoryAvatarStore() : null,
  );
  addTearDown(app.dispose);
  addTearDown(signer.dispose);
  await app.refreshInventory();
  expect(app.stage, AppStage.shell);
  expect(app.canManagePassphraseWallet, isTrue);
  app.selectSection(AppSection.settings);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(brightness),
      home: RepaintBoundary(
        key: captureKey,
        child: ProductShell(controller: app),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (app: app, passphrase: passphrase, vault: vault);
}

Future<void> tapHiddenVault(WidgetTester tester) async {
  final entry = vaultControl(VaultSemanticIds.passphraseEntry);
  await Scrollable.ensureVisible(tester.element(entry), alignment: .5);
  await tester.pumpAndSettle();
  expect(entry.hitTestable(), findsOneWidget);
  await tester.tap(entry.hitTestable());
  await tester.pumpAndSettle();
}

Future<void> expectVisibleNotice(
  WidgetTester tester,
  AppMessage message,
) async {
  final text = find.text(AppCopy.message(message));
  expect(text, findsOneWidget);
  if (isVaultToastCode(message)) {
    expect(find.bySemanticsIdentifier('vault.toast'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 351));
    await tester.pump();
  } else {
    await Scrollable.ensureVisible(tester.element(text), alignment: .5);
    await tester.pumpAndSettle();
    expect(find.bySemanticsIdentifier('vault.toast'), findsNothing);
  }
  expect(text.hitTestable(), findsOneWidget);
  expect(
    find.ancestor(
      of: text,
      matching: find.byWidgetPredicate(
        (widget) => widget is Semantics && widget.properties.liveRegion == true,
      ),
    ),
    findsOneWidget,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final (code, message) in [
    ('vault_unavailable', AppMessage.passphraseUnavailable),
    ('passphrase_not_supported', AppMessage.passphraseUnavailable),
    ('vault_expired', AppMessage.passphraseExpired),
  ]) {
    testWidgets(
      'Settings presents the terminal hidden-vault result for $code',
      (tester) async {
        final rig = await mountSettings(tester);
        rig.passphrase.onLaunch = () => Future.error(NativeFailure(code));
        await tapHiddenVault(tester);
        expect(rig.passphrase.launches, hasLength(1));
        expect(
          rig.vault.inspections,
          code == 'passphrase_not_supported' ? equals(1) : greaterThan(1),
        );
        expect(rig.app.passphraseMessage, message);
        await expectVisibleNotice(tester, message);
        await rig.app.refreshInventory();
        await tester.pumpAndSettle();
        await expectVisibleNotice(tester, message);
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        if (isVaultToastCode(message)) {
          expect(find.text(AppCopy.message(message)), findsNothing);
          await rig.app.refreshInventory();
          await tester.pumpAndSettle();
          expect(find.text(AppCopy.message(message)), findsNothing);
          expect(rig.app.passphraseMessage, message);
        } else {
          await expectVisibleNotice(tester, message);
        }
      },
    );
  }

  for (final code in ['vault_cancelled', 'vault_denied']) {
    testWidgets(
      'Settings stays quiet after deliberate opening cancellation $code',
      (tester) async {
        final rig = await mountSettings(tester);
        rig.passphrase.onLaunch = () => Future.error(NativeFailure(code));
        await tapHiddenVault(tester);
        expect(rig.passphrase.launches, hasLength(1));
        expect(rig.app.passphraseMessage, isNull);
        expect(rig.app.hasPassphraseWallet, isFalse);
        expect(find.bySemanticsIdentifier('vault.toast'), findsNothing);
        expect(find.text('Opening cancelled.'), findsNothing);
        await rig.app.refreshInventory();
        await tester.pumpAndSettle();
        expect(find.bySemanticsIdentifier('vault.toast'), findsNothing);
        expect(find.text('Opening cancelled.'), findsNothing);
      },
    );
  }

  testWidgets('a diagnosed opening cancellation keeps actionable guidance', (
    tester,
  ) async {
    final rig = await mountSettings(tester);
    final diagnostic = NativeSupportDiagnostic.tryParse({
      'version': 1,
      'phase': 'protected-postcheck',
      'reason': 'viewing-internal',
    });
    expect(diagnostic, isNotNull);
    rig.passphrase.onLaunch = () =>
        Future.error(NativeFailure('vault_cancelled', diagnostic: diagnostic));
    await tapHiddenVault(tester);
    expect(rig.app.passphraseMessage, AppMessage.walletChangeBusy);
    expect(rig.app.hasPassphraseWallet, isFalse);
    await expectVisibleNotice(tester, AppMessage.walletChangeBusy);
    expect(find.text('Opening cancelled.'), findsNothing);
  });

  testWidgets('Return starts before focus is lost during sheet exit', (
    tester,
  ) async {
    final rig = await mountSettings(tester);
    await tapHiddenVault(tester);
    await tapHiddenVault(tester);
    await tester.tap(find.text('Return'));
    await tester.pump();
    expect(rig.passphrase.closures, hasLength(1));
    rig.app.onLifecycle(AppLifecycleState.inactive);
    await tester.pump(const Duration(milliseconds: 250));
    rig.app.onLifecycle(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(rig.passphrase.closures, hasLength(1));
    expect(rig.app.hasPassphraseWallet, isFalse);
    expect(find.text('Return'), findsNothing);
  });

  testWidgets('Return survives focus loss while a signing owner retires', (
    tester,
  ) async {
    final rig = RetirementRig();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await rig.dispose();
    });
    await rig.app.refreshInventory();
    rig.app.selectSection(AppSection.settings);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ProductShell(controller: rig.app),
      ),
    );
    await tester.pumpAndSettle();
    await tapHiddenVault(tester);
    expect(rig.app.hasPassphraseWallet, isTrue);
    await tapHiddenVault(tester);
    // Settings offers Return only without private work, so the signing
    // owner arrives while the confirmation is already open.
    await rig.app.requests.start();
    await tester.pump();
    final id = rig.app.requests.operationId;
    expect(rig.app.requests.hasOwner, isTrue);
    final action = find.widgetWithText(VaultButton, 'Return');
    expect(tester.widget<VaultButton>(action).onPressed, isNotNull);

    final retired = Completer<void>();
    rig.request.onTerminate = (_) => retired.future;
    // Native admits a close only in the foreground.
    rig.passphrase.onClose = () async {
      if (!rig.app.isActive) throw const NativeFailure('vault_inactive');
    };
    await tester.tap(find.text('Return'));
    await tester.pump();
    expect(rig.request.terminated, [id]);
    expect(rig.passphrase.closures, isEmpty);
    rig.app.onLifecycle(AppLifecycleState.inactive);
    retired.complete();
    await tester.pump(const Duration(milliseconds: 250));
    expect(rig.app.requests.hasOwner, isFalse);
    expect(rig.passphrase.closures, isEmpty);
    rig.app.onLifecycle(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(rig.passphrase.closures, hasLength(1));
    expect(rig.app.hasPassphraseWallet, isFalse);
    expect(rig.app.passphraseMessage, isNull);
    expect(find.text('Return'), findsNothing);
  });

  testWidgets('Return stays put while a pending read keeps the vault busy', (
    tester,
  ) async {
    final rig = await mountSettings(tester);
    await tapHiddenVault(tester);
    await tapHiddenVault(tester);
    final action = find.widgetWithText(VaultButton, 'Return');
    expect(tester.widget<VaultButton>(action).onPressed, isNotNull);

    final read = Completer<void>();
    final inventory = await rig.vault.inventory();
    rig.vault.onInventory = () async {
      await read.future;
      return inventory;
    };
    final pending = rig.app.refreshInventory();
    await tester.pump();
    expect(rig.app.busy, isTrue);
    expect(rig.app.hasPassphraseWallet, isTrue);
    expect(action, findsOneWidget);
    expect(tester.widget<VaultButton>(action).onPressed, isNull);
    await tester.tap(find.text('Return'));
    await tester.pumpAndSettle();
    expect(find.text('Return'), findsOneWidget);
    expect(rig.passphrase.closures, isEmpty);

    read.complete();
    await pending;
    await tester.pumpAndSettle();
    expect(rig.app.busy, isFalse);
    expect(tester.widget<VaultButton>(action).onPressed, isNotNull);
    await tester.tap(find.text('Return'));
    await tester.pumpAndSettle();
    expect(rig.passphrase.closures, hasLength(1));
    expect(rig.app.hasPassphraseWallet, isFalse);
    expect(find.text('Return'), findsNothing);
  });

  testWidgets('Settings returns quietly after explicit hidden-vault closure', (
    tester,
  ) async {
    final rig = await mountSettings(tester);
    await tapHiddenVault(tester);
    expect(rig.passphrase.launches, hasLength(1));
    expect(rig.app.hasPassphraseWallet, isTrue);
    expect(rig.app.passphraseMessage, isNull);
    expect(find.bySemanticsIdentifier('vault.toast'), findsNothing);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await rig.app.refreshInventory();
    await tester.pumpAndSettle();
    expect(find.text('Hidden vault opened.'), findsNothing);

    await tapHiddenVault(tester);
    expect(find.text('Return'), findsOneWidget);
    await tester.tap(find.text('Return'));
    await tester.pumpAndSettle();
    expect(rig.passphrase.closures, hasLength(1));
    expect(rig.app.hasPassphraseWallet, isFalse);
    expect(find.text('Hidden vault opened.'), findsNothing);
    expect(rig.app.passphraseMessage, isNull);
    expect(find.bySemanticsIdentifier('vault.toast'), findsNothing);
    expect(find.text('Close now'), findsNothing);
    expect(vaultControl(VaultSemanticIds.passphraseEntry), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await rig.app.refreshInventory();
    await tester.pumpAndSettle();
    expect(find.text('Hidden vault closed.'), findsNothing);
    expect(rig.app.passphraseMessage, isNull);
  });

  testWidgets('Settings stays quiet after opening and native context changes', (
    tester,
  ) async {
    final rig = await mountSettings(tester);
    await tapHiddenVault(tester);
    expect(rig.app.passphraseMessage, isNull);
    expect(find.bySemanticsIdentifier('vault.toast'), findsNothing);
    rig.app.setActive(false);
    rig.passphrase.selected = WalletContextKind.base;
    rig.app.setActive(true);
    await rig.app.refreshInventory();
    await tester.pumpAndSettle();
    expect(rig.app.hasPassphraseWallet, isFalse);
    expect(rig.app.passphraseMessage, isNull);
    expect(find.text('Hidden vault opened.'), findsNothing);
  });

  testWidgets(
    'uncertain hidden-vault cleanup keeps recovery guidance visible',
    (tester) async {
      final rig = await mountSettings(tester);
      rig.passphrase.onLaunch = () async =>
          throw const NativeFailure('unknown');
      rig.passphrase.onCancel = () async =>
          throw const NativeFailure('unknown');
      await tapHiddenVault(tester);
      expect(rig.app.passphraseMessage, AppMessage.walletChangeFailed);
      expect(rig.app.stage, AppStage.storageBlocked);
      expect(rig.app.canManageWallet, isFalse);
      expect(find.byType(StorageScreen), findsOneWidget);
      final guidance = rig.app.storageProblem.description;
      expect(guidance, isNotEmpty);
      expect(find.text(guidance), findsOneWidget);
      expect(find.bySemanticsIdentifier(VaultSemanticIds.toast), findsNothing);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(find.byType(StorageScreen), findsOneWidget);
      expect(find.text(guidance), findsOneWidget);
      expect(rig.app.canManageWallet, isFalse);
    },
  );
}
