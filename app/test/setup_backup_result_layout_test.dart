import 'dart:ui' show SemanticsAction, Tristate;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/core/design/theme/vault_icons.dart';
import 'package:vizor_vault/core/design/widgets/result_badge.dart';
import 'package:vizor_vault/core/design/widgets/step_progress.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/core/design/widgets/vault_toast.dart';
import 'package:vizor_vault/features/setup/screens/setup_backup_screens.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'setup_backup_flow_test.dart' show BackupClient, completeBackupQuiz;
import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';
import 'support/material_symbols_test_font.dart';

void main() {
  setUpAll(() async {
    await loadCaptureFonts();
    await loadMaterialSymbolsTestFont();
    if (iosCaptureFontPath.isEmpty) {
      for (final family in ['CupertinoSystemText', 'CupertinoSystemDisplay']) {
        final font = FontLoader(family)
          ..addFont(rootBundle.load('assets/fonts/Geist-Medium.ttf'));
        await font.load();
      }
    }
  });

  testWidgets('split backup confirmation stays in one pane while saving', (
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
    // Advance only public phase receipts. No word display is mounted.
    final flow = rig.app.setupFlow;
    client.next = client.receipt(SetupFlowPhase.backupIntroduction, 3);
    await flow.continueFlow();
    client.next = client.receipt(SetupFlowPhase.wordsReady, 4);
    await flow.continueBackup(SetupBackupAction.revealWords);
    await completeBackupQuiz(flow, client, SetupFlowPhase.backupConfirmed);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ProductShell(controller: rig.app),
      ),
    );
    await tester.pumpAndSettle();
    final save = vaultControl(VaultSemanticIds.setupBackupSave);
    final back = vaultControl(VaultSemanticIds.actionBack);
    void checkPane(Finder action) {
      for (final target in [
        find.byType(StepProgress),
        find.byType(ResultBadge),
        find.text('Backup confirmed'),
        find.textContaining('Protect your vault'),
        action,
      ]) {
        final rect = tester.getRect(target);
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(420));
      }
      final progress = tester
          .widget<StepScaffold>(find.byType(StepScaffold))
          .progress!;
      expect(progress.index, SetupStage.backup.index);
      expect(progress.fraction, 1);
    }

    checkPane(save);
    expect(back.hitTestable(), findsOneWidget);
    client.next = client.receipt(SetupFlowPhase.saving, 7);
    await tester.tap(save);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final busy = vaultControl(VaultSemanticIds.setupCommitBusy);
    checkPane(busy);
    expect(back, findsNothing);
    expect(save, findsNothing);
    await tester.tapAt(tester.getCenter(busy));
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(
      client.actions.where((action) => action == SetupBackupAction.save),
      hasLength(1),
    );
    expect(client.waits, 1);
    expect(client.cancellations, 0);
    expect(flow.saving, isTrue);
    client.completion.complete(client.receipt(SetupFlowPhase.cancelled, 8));
    await tester.pumpAndSettle();
    await launched;
    expect(flow.active, isFalse);
  });

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final (size, scale) in [
      (const Size(375, 812), 1.0),
      (const Size(320, 740), 2.0),
    ]) {
      for (final brightness in Brightness.values) {
        final viewport = (
          name:
              '${platform.name}-${size.width.toInt()}-${(scale * 100).toInt()}-${brightness.name}',
          size: size,
          textScale: scale,
          brightness: brightness,
        );
        for (final state in ['exhausted', 'confirmed', 'saving']) {
          testWidgets('$state result layout ${viewport.name}', (tester) async {
            configureCaptureViewport(tester, viewport, safeArea: true);
            final semantics = tester.ensureSemantics();
            try {
              final screen = state == 'exhausted'
                  ? SetupBackupExhaustedScreen(onShowWords: () {})
                  : SetupBackupConfirmedScreen(
                      saving: state == 'saving',
                      onSave: () {},
                      onBack: () {},
                    );
              final boundary = GlobalKey();
              await tester.pumpWidget(
                MaterialApp(
                  debugShowCheckedModeBanner: false,
                  theme: buildAppTheme(brightness, platform: platform),
                  builder: (_, child) =>
                      RepaintBoundary(key: boundary, child: child!),
                  home: screen,
                ),
              );
              // The busy action intentionally animates forever.
              for (var frame = 0; frame < 8; frame++) {
                await tester.pump(const Duration(milliseconds: 80));
              }
              expect(tester.takeException(), isNull);
              final title = state == 'exhausted'
                  ? 'Check your paper'
                  : 'Backup confirmed';
              final detail = state == 'exhausted'
                  ? 'Three choices were wrong. Vizor Vault shows your 24 words again and restarts from word 1.'
                  : 'Protect your vault on this device to finish setup. Keep your written backup somewhere safe.';
              final action = state == 'exhausted'
                  ? 'Show my words'
                  : 'Save vault';
              final visibleAction = state == 'saving' ? 'Saving…' : action;
              final identifier = switch (state) {
                'exhausted' => VaultSemanticIds.setupBackupShowWordsAgain,
                'saving' => VaultSemanticIds.setupCommitBusy,
                _ => VaultSemanticIds.setupBackupSave,
              };
              final badge = tester.getRect(find.byType(ResultBadge));
              final heading = tester.getRect(find.text(title));
              final description = tester.getRect(find.text(detail));
              final content = badge
                  .expandToInclude(heading)
                  .expandToInclude(description);
              final dock = tester.getRect(find.byType(Dock));
              final bar = tester.getRect(
                find.ancestor(
                  of: find.byType(StepProgress),
                  matching: find.byType(VaultToastAnchor),
                ),
              );
              // The shared result body centres the picture/words above its
              // 36-point foot, with at least 24 points under the progress bar.
              final usable = Rect.fromLTRB(
                24,
                bar.bottom + 24,
                size.width - 24,
                dock.top - 36,
              );
              if (const String.fromEnvironment('VAULT_CAPTURE_DIRECTORY')
                  .isNotEmpty) {
                await captureDesignSurface(
                  tester,
                  boundaryKey: boundary,
                  scenario: 'backup-result-$state',
                  viewport: viewport,
                  primaryControls: [action],
                  evidence: {
                    'fixture': 'Word-free public production widget; no native authority',
                    'platformTheme': platform.name,
                    'contentCenterY': content.center.dy,
                    'usableCenterY': usable.center.dy,
                    'badgeSize': badge.width,
                    'badgeToTitleGap': heading.top - badge.bottom,
                    'titleToDetailGap': description.top - heading.bottom,
                    'actionIdentifier': identifier,
                    'saving': state == 'saving',
                  },
                );
              }
              expect(badge.size, const Size(72, 72));
              // Migrated from the retired native public-status renderer:
              // assert the mark on the actual shared result screen.
              final badgeFinder = find.byType(ResultBadge);
              final mark = tester.widget<Icon>(
                find.descendant(of: badgeFinder, matching: find.byType(Icon)),
              );
              final colors = tester.element(badgeFinder).colors;
              expect(mark.size, 36);
              expect(
                mark.icon,
                state == 'exhausted' ? VaultIcons.alert : VaultIcons.check,
              );
              expect(
                mark.color,
                state == 'exhausted' ? colors.onWarn : colors.ok,
              );
              final plate = tester
                  .widget<CustomPaint>(
                    find.descendant(
                      of: badgeFinder,
                      matching: find.byType(CustomPaint),
                    ),
                  )
                  .painter!;
              void paintPlate(Canvas canvas) => plate.paint(canvas, badge.size);
              expect(
                paintPlate,
                paints..circle(
                  x: 36,
                  y: 36,
                  radius: 36,
                  style: PaintingStyle.fill,
                  color: state == 'exhausted' ? colors.warn : colors.okSoft,
                ),
              );
              expect(paintPlate, paintsExactlyCountTimes(#drawCircle, 1));
              expect(
                paintPlate,
                paintsExactlyCountTimes(#drawArc, 0),
                reason: 'The settled result has no lasting outline.',
              );
              expect(badge.bottom, lessThan(heading.top));
              expect(heading.bottom, lessThan(description.top));
              if (scale == 1) {
                expect(
                  content.center.dy,
                  closeTo(usable.center.dy, 1),
                  reason: 'The result should fill the middle above the dock',
                );
                expect(heading.top - badge.bottom, closeTo(28, .1));
                expect(description.top - heading.bottom, closeTo(20, .1));
              } else {
                for (final scroll in tester.stateList<ScrollableState>(
                  find.byType(Scrollable),
                )) {
                  scroll.position.jumpTo(scroll.position.maxScrollExtent);
                }
                await tester.pump();
                expect(tester.takeException(), isNull);
                expect(
                  tester.getRect(find.text(detail)).bottom,
                  lessThanOrEqualTo(dock.top),
                );
                for (final paragraph
                    in tester.renderObjectList<RenderParagraph>(
                      find.byType(RichText),
                    )) {
                  expect(paragraph.didExceedMaxLines, isFalse);
                }
              }
              expect(find.text(visibleAction).hitTestable(), findsOneWidget);
              expect(
                find.byType(BackChevron),
                state == 'confirmed' ? findsOneWidget : findsNothing,
              );
              final data = tester
                  .getSemantics(find.bySemanticsIdentifier(identifier))
                  .getSemanticsData();
              expect(data.label, action);
              expect(
                data.flagsCollection.isEnabled,
                state == 'saving' ? Tristate.isFalse : Tristate.isTrue,
              );
              expect(data.hasAction(SemanticsAction.tap), state != 'saving');
            } finally {
              semantics.dispose();
            }
          });
        }
      }
    }
  }
}
