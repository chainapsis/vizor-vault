import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/account_name_editor.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/product_shell.dart';

import 'retirement_controller_test.dart' show RetirementRig;

void main() {
  testWidgets(
    'Lock disposes even a non-dismissible dialog above a pushed page',
    (tester) async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      await tester.pumpWidget(
        MaterialApp(home: ProductShell(controller: rig.app)),
      );
      await tester.pumpAndSettle();
      final root = tester.element(find.byType(HomeScreen));
      unawaited(
        Navigator.of(root).push(
          MaterialPageRoute<void>(
            builder: (context) => Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () {
                    unawaited(
                      showDialog<void>(
                        context: context,
                        useRootNavigator: false,
                        builder: (_) => const PopScope(
                          canPop: false,
                          child: AlertDialog(
                            content: Text('Old wallet dialog'),
                          ),
                        ),
                      ),
                    );
                  },
                  child: const Text('Open dialog'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open dialog'));
      await tester.pumpAndSettle();
      expect(find.text('Old wallet dialog'), findsOneWidget);
      final lock = Completer<void>();
      rig.vault.onLock = () => lock.future;
      rig.vault.onEntry = () async => const VaultEntryCancelled();
      final pending = rig.app.lockWallet();
      await tester.pump();
      expect(find.text('Old wallet dialog'), findsNothing);
      expect(find.text('Open dialog'), findsNothing);
      lock.complete();
      await pending;
      await tester.pumpAndSettle();
    },
  );

  testWidgets('wallet Lock removes all old routes without an exit animation', (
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
    final context = tester.element(find.byType(SettingsScreen));
    unawaited(
      showAccountNameEditorSheet(context, controller: rig.app.accountNames),
    );
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(
      find.byKey(const ValueKey('account-name-input')),
    );
    expect(field.controller!.text, 'Main');
    final lateSubmit = field.onSubmitted!;
    final locked = Completer<void>();
    rig.vault.onLock = () => locked.future;
    rig.vault.onEntry = () async => const VaultEntryCancelled();
    final pending = rig.app.lockWallet();
    await tester.pump();
    expect(find.byKey(const ValueKey('account-name-input')), findsNothing);
    expect(find.byType(BottomSheet), findsNothing);
    locked.complete();
    await pending;
    rig.names.stored = AccountDisplayName.fromLocalInput('Second');
    rig.vault.onEntry = null;
    await rig.app.inspectStorage();
    lateSubmit('Old wallet name');
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(rig.names.stored!.customLabel, 'Second');
  });
}
