import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/multi_wallet_screen.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/task_components.dart';
import 'package:vault/ui/vault_semantic_ids.dart';
import 'package:vault/ui/vault_components.dart';

import 'retirement_controller_test.dart' show RetirementRig;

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
      expect(find.text('Enter this wallet’s passcode'), findsNothing);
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
      expect(find.byTooltip('Back'), findsOneWidget);
      rig.vault.onEntry = () async => const VaultEntryCancelled();
      await tester.tap(find.byTooltip('Back'));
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
    await tester.pumpWidget(const MaterialApp(home: WalletRemovedScreen()));
    expect(find.text('Wallet removed'), findsOneWidget);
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
  testWidgets(
    'Lock and held Change passcode are inside Protection without chevrons',
    (tester) async {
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
      VaultListRow row(String id) => tester.widget<VaultListRow>(
        find.byWidgetPredicate(
          (w) => w is VaultListRow && w.semanticsIdentifier == id,
        ),
      );
      final change = row(VaultSemanticIds.settingsChangePasscode);
      final lock = row(VaultSemanticIds.settingsLockWallet);
      expect(change.label, 'Change passcode');
      expect(change.onTap, isNull);
      expect(change.showChevron, isFalse);
      expect(lock.label, 'Lock wallet');
      expect(lock.showChevron, isFalse);
      expect(lock.onTap, isNotNull);
      final lockRow = find.byWidgetPredicate(
        (w) =>
            w is VaultListRow &&
            w.semanticsIdentifier == VaultSemanticIds.settingsLockWallet,
      );
      expect(find.text('Protected by'), findsNothing);
      final surface = find
          .ancestor(of: lockRow, matching: find.byType(VaultSurface))
          .first;
      expect(
        find.descendant(of: surface, matching: find.text('Change passcode')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: surface, matching: find.text('Lock wallet')),
        findsOneWidget,
      );
    },
  );
}
