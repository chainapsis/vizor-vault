import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/features/home/widgets/home_presentation.dart';
import 'package:vizor_vault/features/home/screens/home_status_content.dart';
import 'package:vizor_vault/features/home/screens/home_content.dart';
import 'package:vizor_vault/core/design/widgets/pressable.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/native/account_avatar_client.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/screens/account_avatar_picker.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/model_copy.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/account_name_fakes.dart' show EditorStore;
import 'support/account_avatar_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/retirement_fakes.dart';
import 'support/visual_capture_helpers.dart' show loadCaptureFonts;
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
      // Context observations share the real app's single native session owner.
      sessions: context.sessions,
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
        'unavailable Home keeps its header and puts status plus retry inside the dark card at $scale $brightness',
        (tester) async {
          await host(tester, scale: scale, brightness: brightness);
          expect(find.byType(HomeStatusContent), findsOneWidget);
          expect(find.byType(HomeContent), findsNothing);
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
          expect(find.text('Connect Vizor Wallet'), findsOneWidget);
          final connect = vaultControlAncestor<Pressable>(
            VaultSemanticIds.homeConnectWallet,
          );
          expect(tester.widget<Pressable>(connect).onPressed, isNull);
          expect(find.text('This phone'), findsNothing);
          expect(find.text('Scan request'), findsNothing);
          expect(find.text('Check this vault'), findsOneWidget);
          expect(
            find.text('Check this vault before continuing.'),
            findsOneWidget,
          );
          expect(
            vaultControl(VaultSemanticIds.settingsEntry).hitTestable(),
            findsOneWidget,
          );
          final accessBounds = tester.getRect(find.byType(HomeAccessPanel));
          final retryRect = tester.getRect(
            vaultControl(VaultSemanticIds.settingsRecheck),
          );
          expect(accessBounds.contains(retryRect.center), isTrue);
          await tester.ensureVisible(
            vaultControl(VaultSemanticIds.settingsRecheck),
          );
          await tester.pumpAndSettle();
          final retry = vaultControl(VaultSemanticIds.settingsRecheck)
              .hitTestable();
          expect(retry, findsOneWidget);
          expect(
            vaultControl(VaultSemanticIds.actionScanRequest),
            findsNothing,
          );
          expect(find.text('Vault unavailable'), findsOneWidget);
          expect(tester.getSize(retry).height, greaterThanOrEqualTo(50));
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets(
    'retry keeps its action caption and geometry while pending, then restores healthy Home',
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
        findsNothing,
      );
      expect(find.text('Check wallet…'), findsOneWidget);
      expect(
        tester
            .widget<Pressable>(
              find.descendant(
                of: find.byType(VaultButton),
                matching: find.byType(Pressable),
              ),
            )
            .onPressed,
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
      expect(find.text('Scan request'), findsOneWidget);
      expect(find.text('Check this vault'), findsNothing);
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
    'loading action keeps its caption geometry and resolved foreground',
    (tester) async {
      final theme = buildAppTheme(Brightness.light);
      Widget subject(bool loading) => MaterialApp(
        theme: theme,
        home: Scaffold(
          body: SizedBox(
            width: 320,
            child: VaultButton(
              label: loading ? 'Check wallet…' : 'Check wallet',
              busy: loading,
              onPressed: () {},
            ),
          ),
        ),
      );
      await tester.pumpWidget(subject(false));
      final before = tester.getRect(find.byType(VaultButton));
      await tester.pumpWidget(subject(true));
      await tester.pump(const Duration(milliseconds: 220));
      expect(tester.getRect(find.byType(VaultButton)), before);
      expect(find.text('Check wallet…'), findsOneWidget);
      expect(
        tester
            .widget<Pressable>(
              find.descendant(
                of: find.byType(VaultButton),
                matching: find.byType(Pressable),
              ),
            )
            .onPressed,
        isNull,
      );
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(
        tester.widget<Text>(find.text('Check wallet…')).style!.color,
        tester.element(find.text('Check wallet…')).colors.onPrimary,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
