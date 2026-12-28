import 'dart:async';
import 'dart:ui' show Tristate, SemanticsAction;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart'
    as foundation;
import 'package:vizor_vault/core/native/quiz_display_contract.dart'
    show QuizFeedback;
import 'package:vizor_vault/core/native/word_display_contract.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/recovery/screens/word_display_screen.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'setup_backup_flow_test.dart' show BackupClient;
import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';
import 'support/word_display_actor.dart';
import 'support/quiz_display_actor.dart';

Future<void> paint(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);

  for (final variant in [
    'cancel',
    'consume',
    'inventory',
    'quiz',
    'confirmed',
    'throws',
    'nonterminal',
    'addition-cancel',
    'addition-quiz',
    'addition-confirmed',
  ]) {
    final addition = variant.startsWith('addition-');
    final path = addition ? variant.substring('addition-'.length) : variant;
    testWidgets(
      '$variant setup cancellation keeps public help usable without releasing custody early',
      (tester) async {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        final native = BackupClient()..pendingCancellation = Completer();
        final rig = RetirementRig(recoveryClient: native);
        if (!addition) rig.empty();
        final words = const {'quiz', 'confirmed'}.contains(path)
            ? QuizDisplayActor()
            : WordDisplayActor();
        if (path == 'consume') words.heldConsume = Completer();
        addTearDown(() async {
          rig.dispose();
          words.delivered?.dispose();
          if (!words.terminal.isCompleted) words.end(WordDisplayEnd.cancelled);
          await words.dispose();
        });
        await rig.app.refreshInventory();
        if (addition) {
          await rig.app.addWallet();
          rig.app.continueAdditionIntroduction();
        }
        await rig.app.begin();
        rig.app.continueSetupIntroduction();
        await rig.app.inspectProtection();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: ProductShell(controller: rig.app, wordClient: words),
          ),
        );
        var returned = false;
        unawaited(
          rig.app
              .launchRecovery(RecoveryMode.create)
              .then((_) => returned = true),
        );
        await paint(tester);
        native.next = native.receipt(SetupFlowPhase.backupIntroduction, 3);
        await tester.tap(vaultControl(VaultSemanticIds.setupLockContinue));
        await paint(tester);
        native.next = native.receipt(SetupFlowPhase.wordsReady, 4);
        await tester.tap(vaultControl(VaultSemanticIds.setupBackupRevealWords));
        await paint(tester);
        expect(find.byType(SetupWordDisplayScreen), findsOneWidget);
        if (const {'quiz', 'confirmed'}.contains(path)) {
          native.next = SetupFlowSnapshot(
            id: native.owner.id,
            generation: native.owner.generation,
            revision: 5,
            phase: SetupFlowPhase.quizReady,
            round: path == 'confirmed' ? 24 : 1,
            triesLeft: 3,
          );
          await tester.tap(vaultControl('vault.wordDisplay.continue'));
          await paint(tester);
          expect(vaultControl('vault.quizDisplay.option.1'), findsOneWidget);
          if (path == 'confirmed') {
            await tester.tap(vaultControl('vault.quizDisplay.option.1'));
            await paint(tester);
            await tester.pump(const Duration(milliseconds: 600));
            await paint(tester);
            expect(
              vaultControl(VaultSemanticIds.setupBackupSave),
              findsOneWidget,
            );
          }
        }
        final inventory = rig.app.inventory!;
        final pendingInventory = Completer<VaultInventory>();
        final inspections = rig.vault.authenticatedInspections;
        if (path == 'inventory') {
          rig.vault.onInspect = () => pendingInventory.future;
          rig.vault.onInventory = () => pendingInventory.future;
        } else if (path == 'throws' || path == 'nonterminal') {
          native.pendingCancellation = null;
          if (path == 'throws') {
            native.cancellationFailure = StateError(
              'Synthetic lost cancellation reply',
            );
          } else {
            native.cancellation = native.receipt(SetupFlowPhase.wordsReady, 20);
          }
          rig.vault.onInspect = () =>
              throw StateError('Unconfirmed native storage must not be read');
        }
        await binding.handlePopRoute();
        await paint(tester);
        await tester.pump(const Duration(milliseconds: 500));
        expect(native.cancellations, 0);
        expect(find.text('Discard this setup?'), findsOneWidget);
        expect(
          find.text(
            "The 24 words you were shown won't open a vault. You'll get new ones next time.",
          ),
          findsOneWidget,
        );
        if (!const {'quiz', 'confirmed'}.contains(path)) {
          expect(words.delivered!.disposed, isFalse);
        }
        await tester.tap(vaultControl('vault.setup.discard.keep'));
        await paint(tester);
        await tester.pump(const Duration(milliseconds: 500));
        expect(native.cancellations, 0);
        if (!const {'quiz', 'confirmed'}.contains(path)) {
          expect(words.delivered!.disposed, isFalse);
        }
        await binding.handlePopRoute();
        await paint(tester);
        await tester.pump(const Duration(milliseconds: 500));
        await tester.tap(vaultControl('vault.setup.discard.confirm'));
        await paint(tester);
        expect(rig.app.setupFlow.publicFrame, isNull);
        if (path == 'throws' || path == 'nonterminal') {
          expect(returned, isTrue);
          expect(rig.app.stage, AppStage.storageBlocked);
          expect(rig.app.setupFlow.cleanupUncertain, isTrue);
          expect(rig.app.recoveryBusy, isFalse);
          expect(rig.app.canAttemptRecovery, isFalse);
          expect(rig.vault.authenticatedInspections, inspections);
          expect(find.byType(SetupWordDisplayScreen), findsNothing);
          expect(rig.app.canOpenRecoveryGuide, isTrue);
          await tester.tap(vaultControl(VaultSemanticIds.recoverySteps));
          await paint(tester);
          expect(rig.app.stage, AppStage.recoveryGuide);
          expect(tester.takeException(), isNull);
          return;
        }
        if (path == 'inventory') {
          native.pendingCancellation!.complete(
            native.receipt(SetupFlowPhase.cancelled, 20),
          );
          await paint(tester);
        }
        await tester.pump(const Duration(milliseconds: 800));
        for (final id in [
          VaultSemanticIds.setupCreate,
          VaultSemanticIds.setupRestore,
        ]) {
          final button = tester.widget<foundation.VaultButton>(
            find.byWidgetPredicate(
              (widget) =>
                  widget is foundation.VaultButton && widget.identifier == id,
            ),
          );
          expect(button.busy, isTrue);
          expect(button.onPressed, isNotNull);
          final semantics = tester
              .getSemantics(vaultControl(id))
              .getSemanticsData();
          expect(semantics.flagsCollection.isEnabled, Tristate.isFalse);
          expect(semantics.hasAction(SemanticsAction.tap), isFalse);
        }
        await tester.pump(const Duration(seconds: 3));
        await paint(tester);
        expect(returned, isFalse);
        expect(rig.app.recoveryClosing, isTrue);
        expect(rig.app.recoveryBusy, path != 'inventory');
        expect(rig.app.canAttemptRecovery, isFalse);
        expect(find.byType(SetupWordDisplayScreen), findsNothing);
        expect(vaultControl(VaultSemanticIds.setupCreate), findsOneWidget);
        expect(
          find.text(
            'Setup is still closing. If this stays, close and reopen the app.',
          ),
          findsOneWidget,
        );
        expect(vaultControl('vault.setup.reset.help'), findsNothing);
        for (final id in [
          VaultSemanticIds.setupCreate,
          VaultSemanticIds.setupRestore,
        ]) {
          final button = tester.widget<foundation.VaultButton>(
            find.byWidgetPredicate(
              (widget) =>
                  widget is foundation.VaultButton && widget.identifier == id,
            ),
          );
          expect(button.onPressed, isNull);
        }
        expect(native.cancellations, 1);
        if (path == 'inventory') {
          pendingInventory.complete(inventory);
        } else {
          native.pendingCancellation!.complete(
            native.receipt(SetupFlowPhase.cancelled, 20),
          );
        }
        await paint(tester);
        if (path == 'consume') {
          words.heldConsume!.complete(words.delivered!);
          await paint(tester);
          expect(words.delivered!.disposed, isTrue);
        }
        expect(returned, isTrue);
        expect(rig.app.recoveryClosing, isFalse);
        expect(rig.app.setupFlow.cleanupUncertain, isFalse);
        expect(rig.app.stage, AppStage.welcome);
        expect(
          find.text(
            'Setup is still closing. If this stays, close and reopen the app.',
          ),
          findsNothing,
        );
        expect(find.byType(SetupWordDisplayScreen), findsNothing);
        if (addition) {
          expect(rig.app.walletEntryState, WalletEntryState.adding);
          expect(rig.app.hasViewingContext, isFalse);
          rig.vault.onEntry = () =>
              throw StateError('Discard retry must stay keyless');
        }
        await tester.tap(vaultControl(VaultSemanticIds.setupCreate));
        await paint(tester);
        expect(rig.app.stage, AppStage.checklist);
        if (addition) {
          expect(rig.vault.authenticatedInspections, inspections);
          expect(rig.vault.walletAdditions, 1);
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('system Back on the exhausted backup page keeps setup like iOS', (
    tester,
  ) async {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final native = BackupClient();
    final rig = RetirementRig(recoveryClient: native)..empty();
    final words = QuizDisplayActor()..feedback = QuizFeedback.wrong;
    addTearDown(() async {
      rig.dispose();
      words.delivered?.dispose();
      if (!words.terminal.isCompleted) words.end(WordDisplayEnd.cancelled);
      await words.dispose();
    });
    await rig.app.refreshInventory();
    await rig.app.begin();
    rig.app.continueSetupIntroduction();
    await rig.app.inspectProtection();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ProductShell(controller: rig.app, wordClient: words),
      ),
    );
    unawaited(rig.app.launchRecovery(RecoveryMode.create));
    await paint(tester);
    native.next = native.receipt(SetupFlowPhase.backupIntroduction, 3);
    await tester.tap(vaultControl(VaultSemanticIds.setupLockContinue));
    await paint(tester);
    native.next = native.receipt(SetupFlowPhase.wordsReady, 4);
    await tester.tap(vaultControl(VaultSemanticIds.setupBackupRevealWords));
    await paint(tester);
    native.next = SetupFlowSnapshot(
      id: native.owner.id,
      generation: native.owner.generation,
      revision: 5,
      phase: SetupFlowPhase.quizReady,
      round: 1,
      triesLeft: 1,
    );
    await tester.tap(vaultControl('vault.wordDisplay.continue'));
    await paint(tester);
    await tester.tap(vaultControl('vault.quizDisplay.option.1'));
    await paint(tester);
    await tester.pump(const Duration(milliseconds: 600));
    await paint(tester);
    final exhausted = rig.app.setupFlow.publicFrame;
    expect(exhausted?.phase, SetupFlowPhase.backupExhausted);
    expect(
      vaultControl(VaultSemanticIds.setupBackupShowWordsAgain),
      findsOneWidget,
    );

    await binding.handlePopRoute();
    await paint(tester);
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('Discard this setup?'), findsNothing);
    expect(native.cancellations, 0);
    expect(identical(rig.app.setupFlow.publicFrame, exhausted), isTrue);
    expect(
      vaultControl(VaultSemanticIds.setupBackupShowWordsAgain),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
