import 'package:vault/data/wallet_selection_session.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_avatar.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/signer_network.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/account_avatar_picker.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/passphrase_wallet_badge.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/shared_request_screen.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'account_name_editor_test.dart' show EditorStore;
import 'support/account_avatar_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/request_fakes.dart' show RequestCamera;
import 'support/shared_spend_fixture_service.dart';
import 'support/uiux_round1_capture.dart' show loadCaptureFonts;
import 'support/vault_semantic_finders.dart';

void main() {
  WalletSelectionSession.observe('0100000000000000');
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  late AppController app;
  late VaultController signer;
  late PassphraseFake passphrase;
  late MemoryVaultService vault;
  late RecordingSharedSpendService request;
  late RequestCamera camera;
  late int network, epoch;
  Completer<Object?>? activation;

  setUp(() async {
    network = 1;
    epoch = signerNetworkState.epoch + 1;
    activation = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'networkState') {
            return {'version': 1, 'network': network, 'epoch': epoch};
          }
          if (call.method == 'walletSelectionSession') {
            return {'version': 1, 'session': '0100000000000000'};
          }
          if (call.method == 'networkSwitch') return activation!.future;
          throw MissingPluginException();
        });
    await verifyNativeSignerNetwork();
    signer = VaultController(CustodyObservationNative());
    passphrase = PassphraseFake();
    vault = MemoryVaultService(
      state: VaultState.locked,
      profile: 'android-strongbox',
    );
    request = RecordingSharedSpendService();
    camera = RequestCamera();
    app = AppController(
      signer,
      vaultService: vault,
      passphraseService: passphrase,
      sharedSpendService: request,
      requestCameraService: camera,
      accountDisplayNameStore: EditorStore()
        ..stored = AccountDisplayName.fromLocalInput('Daily spending'),
      accountAvatarStore: MemoryAvatarStore()..stored = AccountAvatar.profile06,
    );
    await app.refreshInventory();
  });
  tearDown(() async {
    app.dispose();
    signer.dispose();
    await request.dispose();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  Future<void> host(
    WidgetTester tester, {
    double scale = 1,
    Brightness brightness = Brightness.light,
  }) async {
    tester.view.physicalSize = scale == 1
        ? const Size(390, 844)
        : const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(brightness),
        home: ProductShell(controller: app),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('Home announces the passphrase context exactly once', (
    tester,
  ) async {
    await tester.runAsync(app.openPassphraseWallet);
    final semantics = tester.ensureSemantics();
    try {
      await host(tester);
      expect(
        find.semantics.byPredicate(
          (node) => node.label.contains('Passphrase wallet'),
        ),
        findsOneWidget,
      );
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('compact hidden wallet header remains clear of the dial', (
    tester,
  ) async {
    tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
    tester.view.viewPadding = const FakeViewPadding(top: 47, bottom: 34);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewPadding);
    await tester.runAsync(app.openPassphraseWallet);
    await host(tester, scale: 2);
    final badge = tester.getRect(find.byType(PassphraseWalletBadge));
    final dial = tester.getRect(
      vaultControl(VaultSemanticIds.actionScanRequest),
    );
    expect(dial.top, greaterThanOrEqualTo(badge.bottom + 12));
  });

  for (final scale in [1.0, 2.0]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        'Home and Settings identify hidden Account 0 without the base alias at $scale $brightness',
        (tester) async {
          await tester.runAsync(app.openPassphraseWallet);
          await host(tester, scale: scale, brightness: brightness);
          expect(find.byType(PassphraseWalletBadge), findsOneWidget);
          expect(find.text('Daily spending'), findsNothing);
          expect(find.text('Account 0'), findsOneWidget);
          final avatar = find.descendant(
            of: find.byType(HomeScreen),
            matching: find.byType(AccountAvatarImage),
          );
          expect(tester.widget<AccountAvatarImage>(avatar).avatar, isNull);
          final badge = tester.getRect(find.byType(PassphraseWalletBadge));
          final settings = tester.getRect(
            vaultControl(VaultSemanticIds.settingsEntry),
          );
          expect(badge.top, greaterThanOrEqualTo(settings.bottom));
          expect(
            badge.top,
            greaterThanOrEqualTo(tester.getRect(avatar).bottom),
          );
          expect(badge.center.dx, closeTo(tester.getRect(avatar).center.dx, 1));
          expect(
            badge.right,
            lessThanOrEqualTo(tester.view.physicalSize.width),
          );
          expect(
            tester.getRect(find.byKey(const ValueKey('home-lock-artwork'))).top,
            greaterThanOrEqualTo(badge.bottom + 12),
          );
          expect(tester.takeException(), isNull);
          await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
          await tester.pumpAndSettle();
          expect(find.byType(PassphraseWalletBadge), findsOneWidget);
          expect(find.text('Daily spending'), findsNothing);
          await tester.runAsync(app.closePassphraseWallet);
          await tester.pumpAndSettle();
          expect(find.byType(PassphraseWalletBadge), findsNothing);
          expect(find.text('Daily spending'), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets(
    'Settings retains its hidden badge during committed network presentation refresh',
    (tester) async {
      await tester.runAsync(app.openPassphraseWallet);
      app.selectSection(AppSection.settings);
      await host(tester);
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      expect(app.canSwitchNetwork, isTrue);
      activation = Completer<Object?>();
      final inventory = Completer<VaultInventory>();
      vault.onInventory = () => inventory.future;
      await tester.ensureVisible(
        vaultControl(VaultSemanticIds.settingsNetwork),
      );
      await tester.pumpAndSettle();
      await tester.tap(vaultControl(VaultSemanticIds.settingsNetwork));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('network-testnet-option')));
      await tester.pump();
      network = 2;
      epoch++;
      activation!.complete({'version': 1, 'network': network, 'epoch': epoch});
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
      expect(app.hasPassphraseWallet, isFalse);
      expect(app.networkBusy, isTrue);
      expect(find.byType(PassphraseWalletBadge), findsOneWidget);
      expect(find.text('Daily spending'), findsNothing);
      inventory.complete(
        VaultInventory.fromNative({
          'version': 1,
          'state': 'locked',
          'profile': 'android-strongbox',
          'recoveryEligible': true,
        }),
      );
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      expect(app.hasPassphraseWallet, isTrue);
      expect(find.byType(PassphraseWalletBadge), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'the real request route forwards the locally selected hidden context',
    (tester) async {
      await tester.runAsync(app.openPassphraseWallet);
      await host(tester);
      final permission = Completer<bool>();
      camera.onPermission = () => permission.future;
      final pending = app.openRequestReview();
      await tester.pump();
      expect(
        tester
            .widget<SharedRequestScreen>(find.byType(SharedRequestScreen))
            .isPassphraseWallet,
        isTrue,
      );
      expect(camera.permissions, 1);
      permission.complete(false);
      await tester.runAsync(() async {
        await pending;
        await app.closeRequestReview();
      });
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
