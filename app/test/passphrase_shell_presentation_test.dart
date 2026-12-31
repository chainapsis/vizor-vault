import 'support/wallet_display_lookup_fake.dart';

import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';

import 'dart:async';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:vizor_vault/core/design/theme/vault_icons.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/native/account_avatar_client.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/screens/account_avatar_picker.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/pressable.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:vizor_vault/features/wallet/screens/wallet_entry_public_screen.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/secret_payload.dart';
import 'package:vizor_vault/core/design/widgets/retired_secret_field.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/core/design/motion/vault_motion.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_account_contract.dart';
import 'package:vizor_vault/features/wallet/screens/passphrase_account_screen.dart';
import 'package:vizor_vault/features/wallet/state/passphrase_account_route_controller.dart';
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

final class _ExtraInput implements PassphraseAccountInputClient {
  final submitted = Completer<PassphraseAccountInput?>();
  final terminal = Completer<bool>();
  int cancels = 0;
  @override
  Future<PassphraseAccountInput> begin(String id) async =>
      PassphraseAccountInput(
        CredentialToken.parse(Uint8List.fromList(List.filled(32, 1)))!,
        PassphraseAccountFeedback.none,
      );
  @override
  Future<PassphraseAccountInput?> submit(
    String id,
    CredentialToken token,
    PassphraseAccountPayload payload,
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
  late MemoryAvatarStore avatars;
  late _Names names;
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
          if (call.method == 'selectedWalletSummary') {
            return {'version': 2, 'number': 1, 'count': 1};
          }
          if (call.method == 'selectedWalletDisplayIdentity') {
            throw StateError('Display lookup must use its injected fixture');
          }
          throw MissingPluginException(call.method);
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
    avatars = MemoryAvatarStore()..stored = AccountAvatar.profile06;
    names = _Names()
      ..stored = AccountDisplayName.fromLocalInput('Daily spending');
    app = AppController(
      signer,
      vaultService: vault,

      passphraseService: passphrase..sessions = vault.sessions,
      sharedSpendService: request,
      requestCameraService: camera,
      accountDisplayNameStore: names,
      accountAvatarStore: avatars,
      displayLookupClient:
          WalletDisplayLookupFake.withNativeSelection(
              reply: const DisplayProjectionFixture.defaultReply(),
            )
            ..onRead = (_) async {
              final hidden =
                  passphrase.selected == WalletContextKind.passphrase;
              return DisplayProjectionFixture(
                shortId: hidden ? 'ABCD EF01' : 'A3B6 9B12',
                avatar: hidden ? 2 : 6,
                name: hidden ? 'Valiant Pioneer' : 'Daily spending',
              ).identity;
            },
    );
    final projected = Completer<void>();
    void onProjection() {
      if (app.walletDisplayIdentity != null && !projected.isCompleted) {
        projected.complete();
      }
    }

    app.addListener(onProjection);
    try {
      await app.refreshInventory();
      await projected.future;
    } finally {
      app.removeListener(onProjection);
    }
    expect(app.walletDisplayIdentity?.shortId, 'A3B6 9B12');
    expect(app.walletDisplayIdentity?.name, 'Daily spending');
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

  testWidgets(
    'passphrase stays in one pane while the keyboard resizes the form',
    (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(864, 800)
        ..displayFeatures = const [
          ui.DisplayFeature(
            bounds: Rect.fromLTWH(420, 0, 24, 800),
            type: ui.DisplayFeatureType.hinge,
            state: ui.DisplayFeatureState.postureHalfOpened,
          ),
        ];
      addTearDown(tester.view.reset);
      final input = _ExtraInput();
      final opened = app.passphraseAccounts.run('public-shell-input', input);
      app.passphraseAccounts.admit();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: app),
        ),
      );
      await tester.pumpAndSettle();
      final fields = find.byType(VaultSecretTextField);
      final open = find.byWidgetPredicate(
        (widget) => widget is VaultButton && widget.label == 'Unlock',
      );
      void checkPane(double bottom) {
        for (final target in [
          find.text('Unlock passphrase account'),
          fields.first,
          fields.last,
          open,
        ]) {
          final rect = tester.getRect(target);
          expect(rect.left, greaterThanOrEqualTo(0));
          expect(rect.right, lessThanOrEqualTo(420));
        }
        expect(tester.getRect(open).bottom, lessThanOrEqualTo(bottom));
      }

      checkPane(800);
      expect(tester.widget<VaultButton>(open).onPressed, isNull);
      await tester.tap(find.bySemanticsLabel('Passphrase'));
      tester.testTextInput.enterText('Public fixture');
      tester.view.viewInsets = const FakeViewPadding(bottom: 460);
      await tester.pumpAndSettle();
      checkPane(340);
      await tester.ensureVisible(fields.last);
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Confirm passphrase'));
      tester.testTextInput.enterText('Public fixture');
      await tester.pumpAndSettle();
      expect(
        tester.getRect(fields.last).bottom,
        lessThanOrEqualTo(tester.getRect(open).top),
      );
      expect(open.hitTestable(), findsOneWidget);
      expect(tester.widget<VaultButton>(open).onPressed, isNotNull);
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      checkPane(800);
      expect(tester.widget<VaultButton>(open).onPressed, isNotNull);
      await tester.binding.handlePopRoute();
      await tester.pump();
      input.terminal.complete(false);
      expect(await opened, false);
      expect(input.cancels, 1);
      app.passphraseAccounts.release();
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('committed passphrase swipe survives focus loss during travel', (
    tester,
  ) async {
    app.selectSection(AppSection.settings);
    final input = _ExtraInput();
    final opened = app.passphraseAccounts.run('draft', input);
    app.passphraseAccounts.admit();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light, platform: TargetPlatform.iOS),
        home: ProductShell(controller: app),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    final page = find.byType(PassphraseAccountScreen);
    final drag = await tester.startGesture(const Offset(2, 360));
    await drag.moveBy(const Offset(156, 0));
    await tester.pump();
    final start = tester.getTopLeft(page).dx;
    await drag.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 48));
    expect(
      tester.getTopLeft(page).dx,
      inExclusiveRange(start, tester.getSize(page).width),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(input.cancels, 1);
    expect(await opened, isFalse);
    app.passphraseAccounts.release();
    input.terminal.complete(false);
    await tester.pumpAndSettle();
    expect(page, findsNothing);
    expect(app.section, AppSection.settings);
  });

  for (final checking in [false, true]) {
    testWidgets('shell system Back fences passphrase checking=$checking', (
      tester,
    ) async {
      await tester.runAsync(app.openPassphraseWallet);
      expect(app.hasPassphraseWallet, isTrue);
      expect(app.walletDisplayIdentity?.shortId, 'ABCD EF01');
      expect(app.walletDisplayIdentity?.name, 'Valiant Pioneer');
      app.selectSection(AppSection.settings);
      final input = _ExtraInput();
      final opened = app.passphraseAccounts.run('public-shell-input', input);
      app.passphraseAccounts.admit();
      await host(tester);
      expect(find.byType(PassphraseAccountScreen), findsOneWidget);
      if (checking) {
        await tester.tap(find.bySemanticsLabel('Passphrase'));
        tester.testTextInput.enterText('Public fixture');
        await tester.pump();
        await tester.tap(find.bySemanticsLabel('Confirm passphrase'));
        tester.testTextInput.enterText('Public fixture');
        await tester.pump();
        await tester.tap(
          find.byWidgetPredicate(
            (widget) => widget is VaultButton && widget.label == 'Unlock',
          ),
        );
        await tester.pump();
        expect(app.passphraseAccounts.phase, PassphraseAccountPhase.checking);
        expect(find.byType(VaultRetiredSecretField), findsNWidgets(2));
      }
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(input.cancels, checking ? 0 : 1);
      expect(app.section, AppSection.settings);
      if (checking) {
        expect(app.passphraseAccounts.phase, PassphraseAccountPhase.checking);
        expect(find.byType(PassphraseAccountScreen), findsOneWidget);
        input.submitted.complete(null);
        input.terminal.complete(false);
        await tester.pump();
      } else {
        input.terminal.complete(false);
      }
      expect(await opened, false);
      app.passphraseAccounts.release();
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Home announces the passphrase context exactly once', (
    tester,
  ) async {
    await tester.runAsync(app.openPassphraseWallet);
    expect(app.hasPassphraseWallet, isTrue);
    expect(app.walletDisplayIdentity?.shortId, 'ABCD EF01');
    expect(app.walletDisplayIdentity?.name, 'Valiant Pioneer');
    final semantics = tester.ensureSemantics();
    try {
      await host(tester);
      expect(
        find.semantics.byPredicate(
          (node) => node.label.contains('Hidden vault'),
        ),
        findsNothing,
      );
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('closing retains inert hidden Settings until base adoption', (
    tester,
  ) async {
    await tester.runAsync(app.openPassphraseWallet);
    expect(app.hasPassphraseWallet, isTrue);
    expect(app.walletDisplayIdentity?.shortId, 'ABCD EF01');
    expect(app.walletDisplayIdentity?.name, 'Valiant Pioneer');
    await host(tester);
    await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
    await tester.pumpAndSettle();
    final closed = Completer<void>();
    final observed = Completer<AccountDisplayName?>();
    passphrase.onClose = () => closed.future;
    names.onLoad = () => observed.future;
    final closing = app.closePassphraseWallet();
    await tester.pump();
    final settingsReveal = find.ancestor(
      of: find.bySemanticsIdentifier(VaultSemanticIds.screenSettings),
      matching: find.byType(VaultBodyReveal),
    );
    expect(settingsReveal, findsNothing);
    expect(app.hasViewingContext, isFalse);
    expect(find.text('Hidden vault'), findsNothing);
    expect(find.text('Passphrase account'), findsOneWidget);
    expect(find.byType(WalletEntryPublicScreen), findsNothing);
    expect(find.text('Daily spending'), findsNothing);
    expect(find.text('Vault'), findsWidgets);
    closed.complete();
    await tester.pump();
    expect(find.text('Hidden vault'), findsNothing);
    expect(app.busy, isTrue);
    passphrase.selected = WalletContextKind.base;
    observed.complete(AccountDisplayName.fromLocalInput('Daily spending'));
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

  test('credential context uses the selected vault display name without a mode flag', () async {
    await app.openPassphraseWallet();
    await Future<void>.delayed(Duration.zero);
    expect(app.hasPassphraseWallet, isTrue);
    expect(app.walletDisplayIdentity?.name, 'Valiant Pioneer');
    expect(app.homeWalletName, 'Valiant Pioneer');
    expect(
      app.credentialContext(CredentialFlow.account).vault?.name,
      isNot('Daily spending'),
    );
  });

  testWidgets('compact hidden wallet header remains clear of the dial', (
    tester,
  ) async {
    tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
    tester.view.viewPadding = const FakeViewPadding(top: 47, bottom: 34);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewPadding);
    await tester.runAsync(app.openPassphraseWallet);
    expect(app.hasPassphraseWallet, isTrue);
    expect(app.walletDisplayIdentity?.shortId, 'ABCD EF01');
    expect(app.walletDisplayIdentity?.name, 'Valiant Pioneer');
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
      expect(app.hasPassphraseWallet, isTrue);
      expect(app.walletDisplayIdentity?.shortId, 'ABCD EF01');
      expect(app.walletDisplayIdentity?.name, 'Valiant Pioneer');
      await host(tester);
      final status = Completer<AccountDisplayName?>();
      passphrase.onClose = () async {
        passphrase.selected = WalletContextKind.base;
        throw NativeFailure(code);
      };
      names.onLoad = () => status.future;
      final closing = app.closePassphraseWallet();
      try {
        await tester.pump();
        await tester.pump(const Duration(seconds: 15));
        expect(app.closingPassphrasePresentation, isFalse);
        expect(app.stage, AppStage.storageBlocked);
        expect(app.canManageWallet, isFalse);
        expect(app.canManageWallet, isFalse);
      } finally {
        status.complete(AccountDisplayName.fromLocalInput('Daily spending'));
        for (var i = 0; i < 8; i++) {
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          await tester.pump();
        }
        await closing;
      }
      expect(app.stage, AppStage.storageBlocked);
      expect(app.canManageWallet, isFalse);
      expect(app.homeShowsPassphraseBadge, isFalse);
    });
  }

  testWidgets('late base metadata cannot replace expired close presentation', (
    tester,
  ) async {
    await tester.runAsync(app.openPassphraseWallet);
    expect(app.hasPassphraseWallet, isTrue);
    expect(app.walletDisplayIdentity?.shortId, 'ABCD EF01');
    expect(app.walletDisplayIdentity?.name, 'Valiant Pioneer');
    await host(tester);
    final status = Completer<AccountDisplayName?>();
    names.onLoad = () => status.future;
    final closing = app.closePassphraseWallet();
    await tester.pump();
    expect(app.canManageWallet, isFalse);
    await tester.pump(const Duration(seconds: 15));
    expect(app.stage, AppStage.storageBlocked);
    expect(app.canManageWallet, isFalse);
    expect(app.canManageWallet, isFalse);
    status.complete(AccountDisplayName.fromLocalInput('Daily spending'));
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
    }
    await closing;
    expect(app.stage, AppStage.storageBlocked);
    expect(app.canManageWallet, isFalse);
    expect(app.closingPassphrasePresentation, isFalse);
    expect(tester.takeException(), isNull);
  });

  for (final scale in [1.0, 2.0]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        'Home and Settings use the selected vault own identity at $scale $brightness',
        (tester) async {
          await tester.runAsync(app.openPassphraseWallet);
          expect(app.hasPassphraseWallet, isTrue);
          expect(app.walletDisplayIdentity?.shortId, 'ABCD EF01');
          expect(app.walletDisplayIdentity?.name, 'Valiant Pioneer');
          await host(tester, scale: scale, brightness: brightness);
          expect(find.text('Valiant Pioneer'), findsOneWidget);
          expect(find.text('Hidden vault'), findsNothing);
          expect(find.text('Daily spending'), findsNothing);
          final avatar = find.byType(AccountAvatarImage);
          expect(avatar, findsOneWidget);
          expect(
            tester.widget<AccountAvatarImage>(avatar).avatar,
            AccountAvatar.profile02,
          );
          expect(find.text('Hidden vault'), findsNothing);
          expect(find.text('Close now'), findsNothing);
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
          expect(find.text('Valiant Pioneer'), findsOneWidget);
          expect(find.text('Hidden vault'), findsNothing);
          expect(find.text('Daily spending'), findsNothing);
          final profile = find.ancestor(
            of: vaultControl(VaultSemanticIds.settingsName),
            matching: find.byType(Pressable),
          );
          expect(tester.widget<Pressable>(profile).onPressed, isNotNull);
          expect(
            find.descendant(
              of: profile,
              matching: find.byIcon(VaultIcons.chevronRight),
            ),
            findsOneWidget,
          );
          expect(app.canEditAccountAvatar, isFalse);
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
    'hidden refresh uses snapshot without reading or writing base profile',
    (tester) async {
      await host(tester);
      final nameReads = names.loads;
      final avatarReads = avatars.loads;
      await tester.runAsync(app.openPassphraseWallet);
      expect(app.hasPassphraseWallet, isTrue);
      expect(app.walletDisplayIdentity?.shortId, 'ABCD EF01');
      expect(app.walletDisplayIdentity?.name, 'Valiant Pioneer');
      await tester.runAsync(app.refreshInventory);
      await tester.pumpAndSettle();
      expect(names.loads, nameReads);
      expect(avatars.loads, avatarReads);
      expect(names.saves, 0);
      expect(avatars.saves, 0);
      expect(find.text('Daily spending'), findsNothing);
      expect(app.accountNameAvailable, isFalse);
      expect(app.accountAvatars.allowed, isFalse);
      expect(
        app.accountDisplayName,
        AccountDisplayName.fromStoredName('Valiant Pioneer'),
      );
      expect(app.signingAccountLabel, 'Valiant Pioneer');
      app.onLifecycle(AppLifecycleState.paused);
      expect(app.returnVaultName, isNull);
      expect(app.canEditAccountAvatar, isFalse);
    },
  );

  testWidgets(
    'hidden badge keeps the 375 by 812 Home lock and controls fixed',
    (tester) async {
      tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
      tester.view.viewPadding = const FakeViewPadding(top: 47, bottom: 34);
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
      await host(tester);
      tester.view.physicalSize = const Size(375, 812);
      await tester.pumpAndSettle();
      final lock = find.byKey(const ValueKey('home-lock-artwork'));
      final before = tester.getRect(lock);
      final nameBefore = tester.getRect(
        vaultControl(VaultSemanticIds.homeWalletName),
      );
      await tester.runAsync(app.openPassphraseWallet);
      expect(app.hasPassphraseWallet, isTrue);
      expect(app.walletDisplayIdentity?.shortId, 'ABCD EF01');
      expect(app.walletDisplayIdentity?.name, 'Valiant Pioneer');
      await tester.pumpAndSettle();
      expect(tester.getRect(lock), before);
      final afterName = tester.getRect(
        vaultControl(VaultSemanticIds.homeWalletName),
      );
      expect(afterName.top, nameBefore.top);
      expect(afterName.center.dx, nameBefore.center.dx);
      for (final scroll in tester.stateList<ScrollableState>(
        find.byType(Scrollable),
      )) {
        expect(scroll.position.maxScrollExtent, 0);
      }
      expect(find.text('Hidden vault'), findsNothing);
      expect(find.text('Hidden vault').hitTestable(), findsNothing);
    },
  );

  testWidgets(
    'the real request route forwards the locally selected hidden context',
    (tester) async {
      await tester.runAsync(app.openPassphraseWallet);
      expect(app.hasPassphraseWallet, isTrue);
      expect(app.walletDisplayIdentity?.shortId, 'ABCD EF01');
      expect(app.walletDisplayIdentity?.name, 'Valiant Pioneer');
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

class _Names implements AccountDisplayNameClient {
  final _store = EditorStore();
  set stored(AccountDisplayName value) => _store.stored = value;
  int get saves => _store.saves;
  set onLoad(Future<AccountDisplayName?> Function() read) =>
      _store.onLoad = read;
  @override
  Future<void> save(AccountDisplayName value) => _store.save(value);
  @override
  Future<void> clear() => _store.clear();
  int loads = 0;
  @override
  Future<AccountDisplayName?> load() async {
    loads++;
    return _store.load();
  }
}
