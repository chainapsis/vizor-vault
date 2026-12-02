import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';
import 'package:vizor_vault/core/native/privacy_event_client.dart';
import 'package:vizor_vault/features/wallet/screens/account_name_editor.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/features/setup/screens/how_it_works_screen.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/vault_semantic_finders.dart';

import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';

void main() {
  testWidgets(
    'Lock disposes even a non-dismissible dialog above a pushed page',
    (tester) async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: rig.app),
        ),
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
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(rig.names.stored!.customLabel, 'Second');
  });

  testWidgets(
    'an in-flight Save is refused by its original session while the editor is alive',
    (tester) async {
      const channel = MethodChannel('com.keplr.vizor.vault/native');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      WalletSelectionController.observe('0100000000000000');
      final controller = AccountDisplayNameController(
        PlatformAccountDisplayNameClient(),
      );
      addTearDown(controller.dispose);
      final write = Completer<Object?>();
      var writes = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'vaultPresentationWrite');
        expect((call.arguments as Map)['session'], '0100000000000000');
        writes++;
        return write.future;
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AccountNameEditor(
              controller: controller,
              onFinished: (_) => fail('stale Save accepted'),
            ),
          ),
        ),
      );
      await tester.enterText(
        find.byKey(const ValueKey('account-name-input')),
        'Old wallet name',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(writes, 1);
      controller.invalidate();
      WalletSelectionController.observe('0200000000000000');
      expect(find.byType(AccountNameEditor), findsOneWidget);
      write.completeError(PlatformException(code: 'vault_inactive'));
      await tester.pumpAndSettle();
      expect(controller.value.isDefault, isTrue);
      expect(find.text(ScreenCopy.accountNameSaveFailed), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets(
      'addition cover discards the former route and ACKs the introduction first frame $brightness',
      (tester) async {
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        rig.app.selectSection(AppSection.settings);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(brightness),
            home: ProductShell(controller: rig.app),
          ),
        );
        await tester.pumpAndSettle();
        await rig.app.addWallet();
        await tester.pumpAndSettle();
        expect(rig.app.walletEntryState, WalletEntryState.opened);
        final reply = Completer<WalletAdditionResult>();
        late WalletSelectionRetirement retired;
        rig.vault.onBeginAddition = () {
          retired = rig.walletSelections.retire(1, forAddition: true);
          return reply.future;
        };
        final starting = rig.app.begin();
        for (var index = 0; index < 4; index++) {
          await tester.pump();
        }
        expect(rig.vault.walletAdditions, 1);
        expect(find.byType(HomeScreen), findsNothing);
        expect(find.byType(SettingsScreen), findsNothing);
        expect(find.byType(HowItWorksScreen), findsNothing);
        expect(rig.app.recoveryPresentationCovered, isTrue);
        var rendered = false;
        unawaited(retired.rendered.then((value) => rendered = value));
        await tester.pump();
        expect(rendered, isFalse);
        reply.complete(WalletAdditionResult.locked);
        await tester.pump();
        await starting;
        await tester.pump();
        expect(find.byType(HowItWorksScreen), findsOneWidget);
        expect(find.byType(HomeScreen), findsNothing);
        expect(await retired.rendered, isTrue);
        expect(rig.vault.authenticatedInspections, 1);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'Android system Back returns from untouched addition Welcome to Settings',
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
      await rig.app.addWallet();
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(rig.app.stage, AppStage.shell);
      expect(rig.app.section, AppSection.settings);
      expect(rig.vault.walletLocks, 0);
      expect(rig.vault.walletAdditions, 0);
    },
  );

  for (final protection in [false, true]) {
    testWidgets(
      'Android system Back leaves every prepared addition stage without retaining setup $protection',
      (tester) async {
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        await rig.app.addWallet();
        await rig.app.begin();
        rig.vault.onEntry = () async => const VaultEntryCancelled();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: ProductShell(controller: rig.app),
          ),
        );
        await tester.pumpAndSettle();
        expect(rig.app.stage, AppStage.checklist);
        expect(rig.app.setupIntroductionPending, isTrue);
        expect(find.byType(HowItWorksScreen), findsOneWidget);
        expect(find.text('Add more vaults'), findsOneWidget);
        if (protection) {
          await tester.tap(vaultControl(VaultSemanticIds.setupHowContinue));
          await tester.pumpAndSettle();
          expect(rig.app.setupIntroductionPending, isFalse);
          await checkPhoneThroughPreparation(tester);
          expect(rig.app.stage, AppStage.protection);
          expect(rig.app.setupMode, RecoveryMode.create);
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(rig.app.stage, AppStage.checklist);
          expect(rig.app.setupIntroductionPending, isFalse);
          expect(
            vaultControl(VaultSemanticIds.setupCheckProtection),
            findsOneWidget,
          );
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(rig.app.stage, AppStage.checklist);
          expect(rig.app.setupIntroductionPending, isTrue);
          expect(find.byType(HowItWorksScreen), findsOneWidget);
          expect(find.text('Add more vaults'), findsOneWidget);
        }
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(rig.app.stage, AppStage.welcome);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(rig.app.stage, AppStage.storageBlocked);
        expect(rig.app.walletEntryState, WalletEntryState.closed);
        expect(rig.vault.walletAdditions, 1);
        expect(rig.vault.walletLocks, 1);
        expect(rig.recovery.calls, isEmpty);
      },
    );
  }

  testWidgets(
    'retirement ACK waits for the new closed-wallet frame, even with reduced motion',
    (tester) async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: ProductShell(controller: rig.app),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final oldEpoch = rig.app.walletPresentationEpoch;
      final lock = Completer<void>();
      rig.vault.onLock = () => lock.future;
      rig.vault.onEntry = () async => const VaultEntryCancelled();
      final retirement = rig.walletSelections.retire(1);
      var acknowledged = false;
      unawaited(retirement.rendered.then((value) => acknowledged = value));
      rig.app.acknowledgeRetiredWalletFrame(oldEpoch);
      await tester.idle();
      expect(acknowledged, isFalse);
      await tester.pump();
      expect(find.byType(HomeScreen), findsNothing);
      expect(await retirement.rendered, isTrue);
      lock.complete();
      await tester.pumpAndSettle();
    },
  );
}
