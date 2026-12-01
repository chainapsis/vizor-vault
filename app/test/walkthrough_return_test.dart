import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/features/setup/screens/welcome_screen.dart';

import 'account_name_app_controller_test.dart'
    show RecordingAccountDisplayNameStore;
import 'support/account_avatar_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/vault_semantic_finders.dart';

void main() {
  testWidgets('completed setup cannot retain Welcome behind Home reveal', (
    tester,
  ) async {
    final signer = VaultController(CustodyObservationNative());
    final vault = MemoryVaultService();
    final recovery = RecordingRecoveryService();
    final app = AppController(
      signer,
      vaultService: vault,
      passphraseService: PassphraseFake(),
      recoveryService: recovery,
      accountDisplayNameStore: RecordingAccountDisplayNameStore(),
      accountAvatarStore: MemoryAvatarStore(),
    );
    addTearDown(() {
      app.dispose();
      signer.dispose();
    });
    await app.refreshInventory();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ProductShell(controller: app),
      ),
    );
    expect(find.byType(WelcomeScreen), findsOneWidget);
    // Restore/setup can launch a native modal before the next Flutter frame.
    await app.begin();
    app.continueSetupIntroduction();
    await app.inspectProtection();
    recovery.onLaunch = () async {
      vault
        ..state = VaultState.locked
        ..profile = RecoveryProfile.androidStrongBox.wireId;
      return RecoveryOutcome.completed;
    };
    await app.launchRecovery(RecoveryMode.create);
    expect(app.stage, AppStage.shell);
    await tester.pump();
    expect(find.byType(WelcomeScreen, skipOffstage: false), findsNothing);
    expect(vaultControl(VaultSemanticIds.setupOpenVault), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('Name your vault'), findsOneWidget);
    expect(find.byType(HomeScreen), findsNothing);
    await tester.ensureVisible(vaultControl(VaultSemanticIds.setupOpenVault));
    await tester.tap(vaultControl(VaultSemanticIds.setupOpenVault));
    await tester.pumpAndSettle();
    expect(find.text('Last step'), findsOneWidget);
    await tester.tap(vaultControl(VaultSemanticIds.setupConnectLater));
    await tester.pumpAndSettle();
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(find.byType(WelcomeScreen, skipOffstage: false), findsNothing);
  });

  testWidgets('Settings keeps its scroll offset across the phrase route', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final signer = VaultController(CustodyObservationNative());
    final app = AppController(
      signer,
      vaultService: MemoryVaultService(
        state: VaultState.locked,
        profile: 'android-strongbox',
      ),
      passphraseService: PassphraseFake(),
      accountDisplayNameStore: RecordingAccountDisplayNameStore(),
      accountAvatarStore: MemoryAvatarStore(),
    );
    addTearDown(() {
      app.dispose();
      signer.dispose();
    });
    await app.refreshInventory();
    app.selectSection(AppSection.settings);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ProductShell(controller: app),
      ),
    );
    await tester.pumpAndSettle();
    Finder scrollable() => find
        .descendant(
          of: find.byType(SettingsScreen),
          matching: find.byType(Scrollable),
        )
        .first;
    final position = tester.state<ScrollableState>(scrollable()).position;
    expect(position.maxScrollExtent, greaterThan(0));
    position.jumpTo(position.maxScrollExtent / 2);
    await tester.pumpAndSettle();
    final before = tester.state<ScrollableState>(scrollable()).position.pixels;
    expect(before, greaterThan(0));
    app.openPhraseView();
    await tester.pumpAndSettle();
    await app.closePhraseView();
    await tester.pumpAndSettle();
    final after = tester.state<ScrollableState>(scrollable()).position.pixels;
    expect(after, closeTo(before, .01));
  });
}
