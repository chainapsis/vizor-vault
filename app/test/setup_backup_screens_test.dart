import 'dart:async';
import 'dart:ui' as ui;
import 'dart:ui' show SemanticsAction, Tristate;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/vault_icons.dart';
import 'package:vizor_vault/core/design/widgets/badge_note.dart';
import 'package:vizor_vault/core/design/widgets/step_progress.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/design/widgets/vault_window_layout.dart';
import 'package:vizor_vault/core/native/word_display_contract.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/setup/screens/setup_backup_screens.dart';
import 'package:vizor_vault/features/setup/widgets/setup_commit_action.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'setup_backup_flow_test.dart' show BackupClient, completeBackupQuiz;
import 'support/design_capture.dart';
import 'support/material_symbols_test_font.dart';
import 'support/vault_semantic_finders.dart';
import 'support/word_display_actor.dart';

void main() {
  setUpAll(() async {
    await loadCaptureFonts();
    await loadMaterialSymbolsTestFont();
  });

  testWidgets('split backup retry stays in one pane until words are ready', (
    tester,
  ) async {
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
    final client = BackupClient();
    final rig = RetirementRig(recoveryClient: client)..empty();
    addTearDown(rig.dispose);
    await rig.app.refreshInventory();
    await rig.app.begin();
    rig.app.continueSetupIntroduction();
    await rig.app.inspectProtection();
    final launched = rig.app.launchRecovery(RecoveryMode.create);
    await tester.pumpAndSettle();
    final actor = WordDisplayActor()
      ..heldConsume = Completer<WordDisplayReply>();
    addTearDown(actor.dispose);
    final flow = rig.app.setupFlow;
    client.next = client.receipt(SetupFlowPhase.backupIntroduction, 3);
    await flow.continueFlow();
    client.next = client.receipt(SetupFlowPhase.wordsReady, 4);
    await flow.continueBackup(SetupBackupAction.revealWords);
    await completeBackupQuiz(flow, client, SetupFlowPhase.backupExhausted);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ProductShell(controller: rig.app, wordClient: actor),
      ),
    );
    await tester.pumpAndSettle();
    final retry = vaultControl(VaultSemanticIds.setupBackupShowWordsAgain);
    final page = find.byType(SetupBackupExhaustedScreen);
    final bounds = tester.getRect(retry);
    expect(retry.hitTestable(), findsOneWidget);
    expect(vaultControl(VaultSemanticIds.actionBack), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(flow.publicFrame!.phase, SetupFlowPhase.backupExhausted);
    expect(await flow.startQuiz(flow.publicFrame!, () async {}), isFalse);
    client.next = client.receipt(SetupFlowPhase.wordsReady, 7);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(actor.reads, hasLength(1));
    expect(tester.widget<SetupBackupExhaustedScreen>(page).onShowWords, isNull);
    expect(tester.getRect(retry), bounds);
    await tester.tapAt(bounds.center);
    await tester.pump();
    expect(client.actions, [
      SetupBackupAction.revealWords,
      SetupBackupAction.beginQuiz,
      SetupBackupAction.showWordsAgain,
    ]);
    expect(flow.publicFrame!.phase, SetupFlowPhase.wordsReady);
    for (final target in [
      find.byType(StepProgress),
      find.text('Check your paper'),
      find.textContaining('Three choices'),
      retry,
    ]) {
      expect(tester.getRect(target).right, lessThanOrEqualTo(420));
    }
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Discard this setup?'), findsOneWidget);
    expect(client.cancellations, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    await flow.cancel();
    await tester.pumpAndSettle();
    await launched;
    await tester.pump(const Duration(seconds: 5));
  });

  Future<void> paint(WidgetTester tester) async {
    for (var frame = 0; frame < 8; frame++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
  }

  Future<void> mount(
    WidgetTester tester,
    Widget screen, {
    Size size = const Size(320, 740),
    double scale = 1,
    Brightness brightness = Brightness.light,
    TargetPlatform platform = TargetPlatform.iOS,
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(brightness, platform: platform),
        builder: (context, child) => MediaQuery(
          data: MediaQueryData(
            size: size,
            padding: const EdgeInsets.only(top: 24, bottom: 20),
            viewPadding: const EdgeInsets.only(top: 24, bottom: 20),
            textScaler: TextScaler.linear(scale),
            disableAnimations: true,
          ),
          child: child!,
        ),
        home: screen,
      ),
    );
    await paint(tester);
    expect(tester.takeException(), isNull);
  }

  Finder button(String label) => find.byWidgetPredicate(
    (widget) => widget is VaultButton && widget.label == label,
  );

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final (size, scale, columns) in [
      (const Size(393, 852), 1.0, 3),
      (const Size(320, 740), 2.0, 1),
      (const Size(1024, 768), 1.0, 3),
    ]) {
      testWidgets('covered native grid order ${platform.name} $size $scale', (
        tester,
      ) async {
        await mount(
          tester,
          SetupBackupIntroductionScreen(onShowWords: () {}, onBack: () {}),
          size: size,
          scale: scale,
          platform: platform,
        );
        Rect cell(int number) =>
            tester.getRect(find.byKey(ValueKey('setup-backup-cell-$number')));
        final card = tester.getRect(
          find.byKey(const ValueKey('setup-backup-card')),
        );
        expect(card.width, lessThanOrEqualTo(520));
        expect(card.center.dx, closeTo(size.width / 2, .01));
        expect(
          find.text('Write all 24 words on paper, in order.'),
          findsOneWidget,
        );
        expect(find.text('******'), findsNWidgets(24));
        expect(find.byType(EditableText), findsNothing);
        for (var position = 1; position <= 24; position++) {
          final ordinal = tester.getRect(find.text('$position'));
          expect(ordinal.top, closeTo(cell(position).top, .01));
          expect(cell(position).height, greaterThanOrEqualTo(44));
          if (position > 1) {
            if ((position - 1) % columns == 0) {
              expect(cell(position).top, greaterThan(cell(position - 1).top));
            } else {
              expect(cell(position).top, closeTo(cell(position - 1).top, .01));
              expect(cell(position).left, greaterThan(cell(position - 1).left));
            }
          }
        }
        for (final scroll in tester.stateList<ScrollableState>(
          find.byType(Scrollable),
        )) {
          scroll.position.jumpTo(scroll.position.maxScrollExtent);
        }
        await paint(tester);
        expect(
          tester
              .getRect(
                find.text(
                  'Vizor Vault can never show these words again after setup.',
                ),
              )
              .top,
          greaterThan(cell(24).bottom),
        );
        expect(button('Show words').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }

  void expectBackupProgress(WidgetTester tester, double fraction) {
    final page = tester.widget<StepScaffold>(find.byType(StepScaffold));
    expect(page.progress!.index, SetupStage.backup.index);
    expect(page.progress!.count, 3);
    expect(page.progress!.fraction, fraction);
    expect(page.handlesSystemBack, isFalse);
  }

  testWidgets('introduction reveals only by its caller callback', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      var reveals = 0;
      var backs = 0;
      await mount(
        tester,
        SetupBackupIntroductionScreen(
          onShowWords: () => reveals++,
          onBack: () => backs++,
        ),
      );
      expectBackupProgress(tester, .08);
      expect(
        find.text('Write all 24 words on paper, in order.'),
        findsOneWidget,
      );
      expect(
        find.text('Vizor Vault can never show these words again after setup.'),
        findsOneWidget,
      );
      for (var position = 1; position <= 24; position++) {
        expect(find.text('$position'), findsOneWidget);
      }
      expect(find.bySemanticsLabel('1'), findsNothing);
      expect(find.bySemanticsLabel('24'), findsNothing);
      expect(find.byType(EditableText), findsNothing);
      await tester.tap(button('Show words'));
      await paint(tester);
      expect(reveals, 1);
      expect(find.byType(SetupBackupIntroductionScreen), findsOneWidget);
      await tester.tap(find.byType(BackChevron));
      expect(backs, 1);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets(
    'introduction omits the lock-method reminder and keeps disabled actions',
    (tester) async {
      await mount(
        tester,
        const SetupBackupIntroductionScreen(onShowWords: null, onBack: null),
      );
      expect(
        find.text('You can turn this on later in Settings › Unlock method.'),
        findsNothing,
      );
      expect(
        tester.widget<VaultButton>(button('Show words')).onPressed,
        isNull,
      );
      expect(find.byType(BackChevron), findsNothing);
    },
  );

  testWidgets('backup protection stays with the reveal action', (tester) async {
    var reveals = 0;
    await mount(
      tester,
      SetupBackupIntroductionScreen(
        onShowWords: () => reveals++,
        onBack: () {},
      ),
      size: const Size(375, 812),
    );
    final note = find.byType(BadgeNote);
    expect(tester.widget<BadgeNote>(note).icon, VaultIcons.shield);
    expect(
      find.ancestor(of: note, matching: find.byType(Dock)),
      findsOneWidget,
    );
    expect(
      tester.getRect(note).bottom,
      lessThan(tester.getRect(button('Show words')).top),
    );
    final before = tester.getRect(note);
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable));
    scroll.position.jumpTo(scroll.position.maxScrollExtent);
    await paint(tester);
    expect(tester.getRect(note), before);
    await tester.tap(button('Show words'));
    expect(reveals, 1);
  });

  testWidgets('large-text backup protection follows the complete grid', (
    tester,
  ) async {
    await mount(
      tester,
      SetupBackupIntroductionScreen(onShowWords: () {}, onBack: () {}),
      scale: 2,
    );
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable));
    scroll.position.jumpTo(scroll.position.maxScrollExtent);
    await paint(tester);
    final note = find.byType(BadgeNote);
    expect(
      tester.getRect(note).top,
      greaterThan(tester.getRect(find.text('24')).bottom),
    );
    expect(
      find
          .text('Vizor Vault can never show these words again after setup.')
          .hitTestable(),
      findsOneWidget,
    );
    expect(button('Show words').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('exhausted guidance only requests the native re-reveal', (
    tester,
  ) async {
    var reveals = 0;
    await mount(
      tester,
      SetupBackupExhaustedScreen(onShowWords: () => reveals++),
    );
    expectBackupProgress(tester, .08);
    expect(find.text('Check your paper'), findsOneWidget);
    expect(
      find.text(
        'Three choices were wrong. Vizor Vault shows your 24 words again and restarts from word 1.',
      ),
      findsOneWidget,
    );
    expect(find.byType(BackChevron), findsNothing);
    final retry = vaultControl(VaultSemanticIds.setupBackupShowWordsAgain);
    final bounds = tester.getRect(retry);
    await tester.tap(button('Show my words'));
    await paint(tester);
    expect(reveals, 1);
    expect(find.text('Check your paper'), findsOneWidget);
    await mount(tester, const SetupBackupExhaustedScreen(onShowWords: null));
    expectBackupProgress(tester, .08);
    expect(tester.getRect(retry), bounds);
    expect(
      tester.widget<VaultTaskFrame>(find.byType(VaultTaskFrame)).minimum,
      const Size(272, 148),
    );
    expect(
      tester
          .getSemantics(retry)
          .getSemanticsData()
          .hasAction(SemanticsAction.tap),
      isFalse,
    );
    await tester.tapAt(bounds.center);
    await paint(tester);
    expect(reveals, 1);
    expect(
      tester.widget<VaultButton>(button('Show my words')).onPressed,
      isNull,
    );
  });

  testWidgets(
    'quiz success still needs Save and saving waits for caller state',
    (tester) async {
      var saves = 0;
      var backs = 0;
      await mount(
        tester,
        SetupBackupConfirmedScreen(
          saving: false,
          onSave: () => saves++,
          onBack: () => backs++,
        ),
      );
      expectBackupProgress(tester, 1);
      expect(find.text('Backup confirmed'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await tester.tap(button('Save vault'));
      await paint(tester);
      expect(saves, 1);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await tester.tap(find.byType(BackChevron));
      expect(backs, 1);

      await mount(
        tester,
        SetupBackupConfirmedScreen(
          saving: true,
          onSave: () => saves++,
          onBack: () => backs++,
        ),
      );
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('Saving…'), findsOneWidget);
      expect(find.text('Protecting your vault'), findsNothing);
      expect(find.byType(BackChevron), findsNothing);
      await tester.tap(find.text('Saving…'));
      expect(saves, 1);
      expect(backs, 1);
    },
  );

  testWidgets('Save busy action is disabled and announced', (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      var accepted = 0;
      final action = SetupCommitAction.save(
        busy: true,
        onPressed: () => accepted++,
      );
      await mount(
        tester,
        Scaffold(
          body: Center(child: SizedBox(width: 272, child: action)),
        ),
      );
      const label = 'Save vault';
      final busy = find.byWidgetPredicate(
        (widget) =>
            widget is Semantics &&
            widget.properties.value == 'Protecting your vault',
      );
      final data = tester.getSemantics(busy).getSemanticsData();
      expect(data.label, label);
      expect(data.value, 'Protecting your vault');
      expect(data.flagsCollection.isEnabled, Tristate.isFalse);
      expect(data.flagsCollection.isLiveRegion, isTrue);
      expect(data.hasAction(SemanticsAction.tap), isFalse);
      await tester.tap(find.text('Saving…'));
      expect(accepted, 0);
      expect(find.byType(VaultButton), findsNothing);

      const idle = SetupCommitAction.save(busy: false, onPressed: null);
      await mount(
        tester,
        Scaffold(
          body: Center(child: SizedBox(width: 272, child: idle)),
        ),
      );
      expect(tester.widget<VaultButton>(button(label)).onPressed, isNull);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    } finally {
      semantics.dispose();
    }
  });

  for (final (name, screen, action) in <(String, Widget, String)>[
    (
      'introduction',
      SetupBackupIntroductionScreen(onShowWords: () {}, onBack: () {}),
      'Show words',
    ),
    (
      'exhausted',
      SetupBackupExhaustedScreen(onShowWords: () {}),
      'Show my words',
    ),
    (
      'confirmed',
      SetupBackupConfirmedScreen(saving: false, onSave: () {}, onBack: () {}),
      'Save vault',
    ),
    (
      'saving',
      SetupBackupConfirmedScreen(saving: true, onSave: () {}, onBack: () {}),
      'Saving…',
    ),
  ]) {
    for (final (size, brightness) in [
      (const Size(320, 740), Brightness.light),
      (const Size(320, 740), Brightness.dark),
      (const Size(1024, 768), Brightness.light),
    ]) {
      testWidgets('$name at 200% $size ${brightness.name}', (tester) async {
        await mount(
          tester,
          screen,
          size: size,
          scale: 2,
          brightness: brightness,
        );
        final control = find.text(action);
        expect(control.hitTestable(), findsOneWidget);
        expect(
          tester.getRect(control).bottom,
          lessThanOrEqualTo(size.height - 20),
        );
        final dockTop = tester.getRect(find.byType(Dock)).top;
        for (final scroll in tester.stateList<ScrollableState>(
          find.byType(Scrollable),
        )) {
          scroll.position.jumpTo(scroll.position.maxScrollExtent);
        }
        await paint(tester);
        expect(tester.takeException(), isNull);
        for (final paragraph in tester.renderObjectList<RenderParagraph>(
          find.byType(RichText),
        )) {
          expect(
            paragraph.didExceedMaxLines,
            isFalse,
            reason: paragraph.text.toPlainText(),
          );
        }
        if (name == 'introduction') {
          expect(
            tester.getRect(find.text('24')).bottom,
            lessThanOrEqualTo(dockTop),
          );
        }
      });
    }
  }
}
