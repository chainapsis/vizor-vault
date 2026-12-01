import 'package:vizor_vault/core/design/theme/vault_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/wallet/screens/multi_wallet_screen.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/vault_semantic_finders.dart';

void main() {
  testWidgets(
    'cancelled numeric entry never resurrects the old OS unlock screen',
    (tester) async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      rig.vault.onEntry = () async => const VaultEntryCancelled();
      await rig.app.refreshInventory();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: rig.app),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Unlock wallet'), findsNothing);
      expect(find.text('Wallet locked'), findsNothing);
      expect(find.text('Enter this vault’s passcode'), findsNothing);
      expect(find.text('Storage could not be checked'), findsOneWidget);
      expect(rig.app.hasLockedVault, isFalse);
    },
  );
  testWidgets(
    'untouched adding Welcome has Back and returns to the opened Settings',
    (tester) async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      await rig.app.addWallet();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: rig.app),
        ),
      );
      await tester.pumpAndSettle();
      final back = vaultControl(VaultSemanticIds.actionBack);
      expect(back.hitTestable(), findsOneWidget);
      expect(tester.widget<Semantics>(back).properties.label, 'Back');
      rig.vault.onEntry = () async => const VaultEntryCancelled();
      await tester.tap(back);
      await tester.pumpAndSettle();
      expect(rig.app.walletEntryState, WalletEntryState.opened);
      expect(rig.app.hasLockedVault, isTrue);
      expect(rig.app.stage, AppStage.shell);
      expect(rig.app.section, AppSection.settings);
      expect(rig.vault.walletLocks, 0);
      expect(rig.vault.authenticatedInspections, 1);
    },
  );
  testWidgets('wallet status screens have only approved copy and actions', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: const WalletRemovedScreen(),
      ),
    );
    expect(find.text('Vault removed'), findsOneWidget);
    expect(find.text('Close Vizor Vault and open it again.'), findsOneWidget);
    expect(find.byType(FilledButton), findsNothing);
    var closed = 0;
    await tester.pumpWidget(
      MaterialApp(home: WalletFullScreen(onDone: () => closed++)),
    );
    expect(find.text('Can’t add a wallet'), findsOneWidget);
    expect(
      find.text(
        'This phone holds as many wallets as it can. Remove a wallet first.',
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('Done'));
    expect(closed, 1);
  });
  testWidgets('Lock Vault is available and Change passcode remains held', (
    tester,
  ) async {
    final rig = RetirementRig();
    addTearDown(rig.dispose);
    await rig.app.refreshInventory();
    rig.app.selectSection(AppSection.settings);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ProductShell(controller: rig.app),
      ),
    );
    await tester.pumpAndSettle();
    final lock = vaultControl(VaultSemanticIds.settingsLockWallet);
    expect(vaultControl(VaultSemanticIds.settingsChangePasscode), findsNothing);
    expect(find.text('Change passcode'), findsNothing);
    expect(find.text('Protected by'), findsNothing);
    expect(tester.widget<Semantics>(lock).properties.enabled, isTrue);
    expect(
      find.descendant(of: lock, matching: find.text('Lock Vault')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: lock, matching: find.byIcon(VaultIcons.chevronRight)),
      findsNothing,
    );
    await tester.ensureVisible(lock);
    expect(lock.hitTestable(), findsOneWidget);
  });
}
