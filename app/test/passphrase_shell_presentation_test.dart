import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/native/account_avatar_client.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/screens/account_avatar_picker.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:vizor_vault/features/wallet/screens/wallet_entry_public_screen.dart';
import 'package:vizor_vault/features/home/screens/home_content.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/secret_payload.dart';
import 'package:vizor_vault/core/design/widgets/retired_secret_field.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/features/wallet/native/extra_word_contract.dart';
import 'package:vizor_vault/features/wallet/screens/extra_word_screen.dart';
import 'package:vizor_vault/features/wallet/state/extra_word_route_controller.dart';
import 'package:vizor_vault/features/signing/screens/shared_request_screen.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/account_name_fakes.dart' show EditorStore;
import 'support/account_avatar_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/request_fakes.dart' show RequestCamera;
import 'support/shared_spend_fixture_service.dart';
import 'support/visual_capture_helpers.dart' show loadCaptureFonts;
import 'support/vault_semantic_finders.dart';

final class _ExtraInput implements ExtraWordInputClient {
  final submitted = Completer<ExtraWordInput?>();
  final terminal = Completer<bool>();
  int cancels = 0;
  @override
  Future<ExtraWordInput> begin(String id) async => ExtraWordInput(
    CredentialToken.parse(Uint8List.fromList(List.filled(32, 1)))!,
    ExtraWordFeedback.none,
  );
  @override
  Future<ExtraWordInput?> submit(
    String id,
    CredentialToken token,
    ExtraWordPayload payload,
  ) {
    final bytes = token.take();
    bytes.fillRange(0, bytes.length, 0);
    payload.encodeOnce((_, _) => ByteData(0));
    return submitted.future;
  }

  @override
  Future<bool> awaitOpened(String id) => terminal.future;
  @override
  Future<void> cancelInput(String id) async {
    cancels += 1;
  }
}

void main() {
  WalletSelectionController.observe('0100000000000000');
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

  for (final checking in [false, true]) {
    testWidgets('shell system Back fences extra word checking=$checking', (
      tester,
    ) async {
      await tester.runAsync(app.openPassphraseWallet);
      app.selectSection(AppSection.settings);
      final input = _ExtraInput();
      final opened = app.extraWords.run('public-shell-input', input);
      app.extraWords.admit();
      await host(tester);
      expect(find.byType(ExtraWordScreen), findsOneWidget);
      if (checking) {
        await tester.tap(find.bySemanticsLabel('Extra word'));
        tester.testTextInput.enterText('Public fixture');
        await tester.pump();
        await tester.tap(find.bySemanticsLabel('Confirm extra word'));
        tester.testTextInput.enterText('Public fixture');
        await tester.pump();
        await tester.tap(
          find.byWidgetPredicate(
            (widget) => widget is VaultButton && widget.label == 'Open',
          ),
        );
        await tester.pump();
        expect(app.extraWords.phase, ExtraWordPhase.checking);
        expect(find.byType(VaultRetiredSecretField), findsNWidgets(2));
      }
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(input.cancels, checking ? 0 : 1);
      expect(app.section, AppSection.settings);
      if (checking) {
        expect(app.extraWords.phase, ExtraWordPhase.checking);
        expect(find.byType(ExtraWordScreen), findsOneWidget);
        input.submitted.complete(null);
        input.terminal.complete(false);
        await tester.pump();
      } else {
        input.terminal.complete(false);
      }
      expect(await opened, false);
      app.extraWords.release();
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    });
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
          (node) => node.label.contains('Hidden vault'),
        ),
        findsOneWidget,
      );
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('closing retains inert hidden Settings until base adoption', (
    tester,
  ) async {
    await tester.runAsync(app.openPassphraseWallet);
    await host(tester);
    await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
    await tester.pumpAndSettle();
    final closed = Completer<void>();
    final observed = Completer<WalletContextKind>();
    passphrase.onClose = () => closed.future;
    passphrase.onContext = () => observed.future;
    final closing = app.closePassphraseWallet();
    await tester.pump();
    expect(app.hasViewingContext, isFalse);
    expect(find.text('Hidden vault'), findsOneWidget);
    expect(find.text('Close hidden vault'), findsOneWidget);
    expect(find.byType(WalletEntryPublicScreen), findsNothing);
    expect(find.text('Daily spending'), findsNothing);
    closed.complete();
    await tester.pump();
    expect(find.text('Hidden vault'), findsOneWidget);
    expect(app.busy, isTrue);
    passphrase.selected = WalletContextKind.base;
    observed.complete(WalletContextKind.base);
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await closing;
    await tester.pumpAndSettle();
    expect(find.text('Hidden vault'), findsNothing);
    expect(find.text('Daily spending'), findsOneWidget);
    expect(app.busy, isFalse);
    expect(tester.takeException(), isNull);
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
    final badge = tester.getRect(vaultControl(VaultSemanticIds.homeWalletName));
    final dial = tester.getRect(
      vaultControl(VaultSemanticIds.actionScanRequest),
    );
    expect(dial.top, greaterThanOrEqualTo(badge.bottom + 12));
  });

  for (final code in ['vault_expired', 'vault_cancelled', 'vault_denied']) {
    testWidgets('failed close $code cannot retain hidden paint indefinitely', (
      tester,
    ) async {
      await tester.runAsync(app.openPassphraseWallet);
      await host(tester);
      final status = Completer<WalletContextKind>();
      passphrase.onClose = () async {
        throw NativeFailure(code);
      };
      passphrase.onContext = () => status.future;
      final closing = app.closePassphraseWallet();
      try {
        await tester.pump();
        await tester.pump(const Duration(seconds: 15));
        expect(app.closingPassphrasePresentation, isFalse);
        expect(app.stage, AppStage.storageBlocked);
        expect(app.hasViewingContext, isFalse);
        expect(app.canManageWallet, isFalse);
      } finally {
        status.complete(WalletContextKind.passphrase);
        for (var i = 0; i < 8; i++) {
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          await tester.pump();
        }
        await closing;
      }
      expect(app.stage, AppStage.storageBlocked);
      expect(app.hasViewingContext, isFalse);
      expect(app.homeShowsPassphraseBadge, isFalse);
    });
  }

  testWidgets('late base status cannot replace expired close presentation', (
    tester,
  ) async {
    await tester.runAsync(app.openPassphraseWallet);
    await host(tester);
    final status = Completer<WalletContextKind>();
    passphrase.onContext = () => status.future;
    final closing = app.closePassphraseWallet();
    await tester.pump();
    expect(app.hasViewingContext, isFalse);
    await tester.pump(const Duration(seconds: 15));
    expect(app.stage, AppStage.storageBlocked);
    expect(app.hasViewingContext, isFalse);
    expect(app.canManageWallet, isFalse);
    status.complete(WalletContextKind.base);
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
    }
    await closing;
    expect(app.stage, AppStage.storageBlocked);
    expect(app.hasViewingContext, isFalse);
    expect(app.closingPassphrasePresentation, isFalse);
    expect(tester.takeException(), isNull);
  });

  for (final scale in [1.0, 2.0]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        'Home and Settings identify the hidden vault without the base alias at $scale $brightness',
        (tester) async {
          await tester.runAsync(app.openPassphraseWallet);
          await host(tester, scale: scale, brightness: brightness);
          expect(find.text('Hidden vault'), findsOneWidget);
          expect(find.text('Daily spending'), findsNothing);
          final avatar = find.byType(PassphraseWalletAvatar);
          expect(avatar, findsOneWidget);
          expect(
            find.descendant(
              of: find.byType(HomeScreen),
              matching: find.byType(AccountAvatarImage),
            ),
            findsNothing,
          );
          final badge = tester.getRect(
            vaultControl(VaultSemanticIds.homeWalletName),
          );
          final settings = tester.getRect(
            vaultControl(VaultSemanticIds.settingsEntry),
          );
          expect(badge.overlaps(settings), isFalse);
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
          expect(find.text('Hidden vault'), findsOneWidget);
          expect(find.text('Daily spending'), findsNothing);
          await tester.runAsync(app.closePassphraseWallet);
          await tester.pumpAndSettle();
          expect(find.text('Hidden vault'), findsNothing);
          expect(find.text('Daily spending'), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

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
