import 'package:vault/ui/home_presentation.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_avatar.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/passphrase_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/account_avatar_picker.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/copy/model_copy.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/task_components.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'account_name_editor_test.dart' show EditorStore;
import 'support/account_avatar_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/retirement_fakes.dart';
import 'support/uiux_round1_capture.dart' show loadCaptureFonts;
import 'support/vault_semantic_finders.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  late VaultController signer;
  late AppController app;
  late PassphraseFake context;
  late MemoryVaultService vault;

  setUp(() async {
    signer = VaultController(CustodyObservationNative());
    context = PassphraseFake()..selected = WalletContextKind.unavailable;
    vault = MemoryVaultService(
      state: VaultState.locked,
      profile: 'android-strongbox',
    );
    app = AppController(
      signer,
      vaultService: vault,
      networkService: RemovalNetworkService(),
      passphraseService: context,
      accountDisplayNameStore: EditorStore()
        ..stored = AccountDisplayName.fromLocalInput('Public base alias'),
      accountAvatarStore: MemoryAvatarStore()..stored = AccountAvatar.profile06,
    );
    await app.refreshInventory();
    expect(app.homeAccessUnavailable, isTrue);
  });

  tearDown(() {
    app.dispose();
    signer.dispose();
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

  for (final scale in [1.0, 2.0]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        'unavailable Home shows one status and central dial retry at $scale $brightness',
        (tester) async {
          await host(tester, scale: scale, brightness: brightness);
          final home = find.byType(HomeScreen);
          expect(
            find.descendant(
              of: home,
              matching: find.byType(AccountAvatarImage),
            ),
            findsNothing,
          );
          expect(find.text('Public base alias'), findsNothing);
          expect(find.text('Ready to sign'), findsNothing);
          expect(find.text('Connect wallet'), findsOneWidget);
          expect(
            tester
                .widget<HomeActionTile>(
                  find.ancestor(
                    of: find.text('Connect wallet'),
                    matching: find.byType(HomeActionTile),
                  ),
                )
                .onTap,
            isNull,
          );
          expect(find.text('This phone'), findsNothing);
          expect(find.text('Scan Request'), findsNothing);
          expect(find.text('Check this wallet'), findsOneWidget);
          expect(
            find.text('Check this wallet before continuing.'),
            findsOneWidget,
          );
          expect(
            vaultControl(VaultSemanticIds.settingsEntry).hitTestable(),
            findsOneWidget,
          );
          final darkCard = tester.getRect(
            find.byKey(const ValueKey('home-vault-card')),
          );
          final retryRect = tester.getRect(
            vaultControl(VaultSemanticIds.settingsRecheck),
          );
          expect(darkCard.contains(retryRect.center), isTrue);
          await tester.ensureVisible(
            vaultControl(VaultSemanticIds.settingsRecheck),
          );
          await tester.pumpAndSettle();
          final retry = vaultControl(VaultSemanticIds.settingsRecheck)
              .hitTestable();
          expect(retry, findsOneWidget);
          expect(tester.getSize(retry).width, 190);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets(
    'retry keeps its label and geometry while pending, then restores healthy Home',
    (tester) async {
      await host(tester);
      final read = Completer<VaultInventory>();
      vault.onInventory = () => read.future;
      final retry = vaultControl(VaultSemanticIds.settingsRecheck);
      final rect = tester.getRect(retry);
      await tester.tap(retry);
      await tester.pump();
      expect(tester.getRect(retry), rect);
      expect(
        find.descendant(
          of: retry,
          matching: find.byType(CircularProgressIndicator),
        ),
        findsOneWidget,
      );
      expect(
        tester
            .widget<Opacity>(
              find.descendant(of: retry, matching: find.byType(Opacity)).first,
            )
            .opacity,
        1,
        reason: 'A pending check is in progress, not unavailable.',
      );
      expect(find.text('Check wallet'), findsOneWidget);
      expect(
        tester
            .widget<HomeDialButton>(
              find
                  .ancestor(of: retry, matching: find.byType(HomeDialButton))
                  .first,
            )
            .onTap,
        isNull,
      );
      context.selected = WalletContextKind.base;
      read.complete(
        VaultInventory.fromNative({
          'version': 1,
          'state': 'locked',
          'profile': 'android-strongbox',
          'recoveryEligible': true,
        }),
      );
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      expect(app.homeAccessUnavailable, isFalse);
      expect(find.text('Public base alias'), findsOneWidget);
      expect(find.text('Scan Request'), findsOneWidget);
      expect(find.text('Check this wallet'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'retry failure keeps the existing storage cause instead of inventing a Home success',
    (tester) async {
      await host(tester);
      vault.onInventory = () =>
          Future.error(const NativeFailure('vault_storage'));
      await tester.tap(vaultControl(VaultSemanticIds.settingsRecheck));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      expect(app.stage, AppStage.storageBlocked);
      expect(find.byType(StorageScreen), findsOneWidget);
      expect(find.text(app.storageProblem.description), findsOneWidget);
      expect(find.text('Ready to sign'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'loading action keeps its label geometry and resolved foreground',
    (tester) async {
      final theme = buildAppTheme(Brightness.light).copyWith(
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            disabledBackgroundColor: const Color(0xff151b1d),
            disabledForegroundColor: const Color(0xfff8f7f3),
          ),
        ),
      );
      Widget subject(bool loading) => MaterialApp(
        theme: theme,
        home: Scaffold(
          body: VaultButton(
            label: 'Check wallet',
            loading: loading,
            onPressed: () {},
          ),
        ),
      );
      await tester.pumpWidget(subject(false));
      final before = tester.getRect(find.byType(VaultButton));
      await tester.pumpWidget(subject(true));
      await tester.pump(const Duration(milliseconds: 220));
      expect(tester.getRect(find.byType(VaultButton)), before);
      expect(find.text('Check wallet'), findsOneWidget);
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      expect(
        tester
            .widget<CircularProgressIndicator>(
              find.byType(CircularProgressIndicator),
            )
            .color,
        const Color(0xfff8f7f3),
      );
      expect(tester.takeException(), isNull);
    },
  );
}
