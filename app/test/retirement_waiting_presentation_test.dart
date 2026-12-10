import 'dart:async';
import 'dart:ui' show SemanticsAction;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/copy/app_copy.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/grouped.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart'
    as foundation;
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/native/retirement_client.dart';
import 'package:vizor_vault/features/wallet/screens/retirement_screen.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/design_capture.dart' show loadCaptureFonts;
import 'support/vault_semantic_finders.dart';

Future<void> _flush() => Future<void>.delayed(Duration.zero);

Future<void> _paint(WidgetTester tester) async {
  await tester.runAsync(_flush);
  await tester.pump();
  await tester.runAsync(_flush);
  await tester.pump(const Duration(milliseconds: 400));
  await tester.runAsync(_flush);
}

void main() {
  setUpAll(loadCaptureFonts);

  Future<RetirementRig> mount(
    WidgetTester tester,
    Brightness brightness,
    bool reduced,
  ) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final rig = RetirementRig();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await rig.dispose();
    });
    await rig.app.refreshInventory();
    rig.app.selectSection(AppSection.settings);
    rig.app.openRetirement();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(brightness),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
          child: child!,
        ),
        home: ProductShell(controller: rig.app),
      ),
    );
    await tester.pumpAndSettle();
    return rig;
  }

  Finder approval() => vaultControl(VaultSemanticIds.retirementApprove);

  void expectNoSpinner() {
    expect(
      find.descendant(
        of: find.byType(RetirementScreen),
        matching: find.byType(CircularProgressIndicator),
      ),
      findsNothing,
    );
  }

  for (final brightness in Brightness.values) {
    for (final code in [
      'vault_unavailable',
      'vault_storage',
      'vault_cleanup_unconfirmed',
    ]) {
      testWidgets(
        'removal failure omits the name card after confirmation $code ${brightness.name}',
        (tester) async {
          final rig = await mount(tester, brightness, false);
          expect(find.text('Main'), findsOneWidget);
          expect(find.byType(GroupCard), findsOneWidget);
          rig.retirement.onLaunch = (_) => Future.error(NativeFailure(code));
          rig.retirement.onCancel = (_) => Future.error(NativeFailure(code));
          await rig.app.launchRetirement();
          await _paint(tester);
          await tester.pumpAndSettle();
          expect(find.text('Main'), findsNothing);
          expect(find.byType(GroupCard), findsNothing);
          expect(find.byType(SlideToApprove), findsNothing);
          expect(rig.retirement.launches, hasLength(1));
          expect(rig.app.stage, AppStage.retirement);
          expect(tester.takeException(), isNull);
        },
      );
    }
    for (final reduced in [false, true]) {
      final variant =
          '${brightness.name} ${reduced ? 'reduced' : 'normal'} motion';
      testWidgets(
        'pending removal retains confirmation and rejects repeated input $variant',
        (tester) async {
          final rig = await mount(tester, brightness, reduced);
          final native = Completer<RetirementStatus>();
          rig.retirement.onLaunch = (_) => native.future;
          final content = find.byKey(
            const ValueKey('retirement-decision-content'),
          );
          final dock = find.byKey(
            const ValueKey('retirement-primary-action-dock'),
          );
          final beforeContent = tester.getRect(content);
          final beforeDock = tester.getRect(dock);
          final contentElement = tester.element(content);
          final description = ScreenCopy.removeWalletDescription('Main');
          expect(find.text(ScreenCopy.removeThisWallet), findsOneWidget);
          expect(find.text(description), findsOneWidget);
          expect(find.text('Main'), findsOneWidget);
          tester.semantics.tap(
            vaultSemanticsControl(VaultSemanticIds.retirementApprove),
          );
          await _paint(tester);
          expect(rig.app.retirementBusy, isTrue);
          expect(rig.retirement.launches, hasLength(1));
          expect(tester.element(content), same(contentElement));
          expect(tester.getRect(content), beforeContent);
          expect(tester.getRect(dock), beforeDock);
          expect(find.text(ScreenCopy.removeThisWallet), findsOneWidget);
          expect(find.text(description), findsOneWidget);
          expect(find.text('Main'), findsOneWidget);
          expectNoSpinner();
          final slide = tester.widget<SlideToApprove>(
            find.byType(SlideToApprove),
          );
          expect(slide.enabled, isFalse);
          expect(slide.label, ScreenCopy.removingWallet);
          expect(slide.compactLabel, ScreenCopy.removingWallet);
          expect(
            tester
                .getSemantics(approval())
                .getSemanticsData()
                .hasAction(SemanticsAction.tap),
            isFalse,
          );
          expect(
            find.ancestor(
              of: find.byType(SlideToApprove),
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is Semantics && widget.properties.liveRegion == true,
              ),
            ),
            findsWidgets,
          );
          tester.semantics.performAction(
            vaultSemanticsControl(VaultSemanticIds.retirementApprove),
            SemanticsAction.tap,
            checkForAction: false,
          );
          final bounds = tester.getRect(approval());
          await tester.dragFrom(
            Offset(bounds.left + 28, bounds.center.dy),
            Offset(bounds.width - 56, 0),
          );
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.sendKeyEvent(LogicalKeyboardKey.space);
          unawaited(tester.binding.handlePopRoute());
          await _paint(tester);
          expect(rig.retirement.launches, hasLength(1));
          expect(rig.retirement.cancellations, isEmpty);
          expect(rig.app.stage, AppStage.retirement);
          native.complete(RetirementStatus.cancelled);
          await _paint(tester);
          expect(rig.app.retirementBusy, isFalse);
          expect(rig.app.retirementMessage, AppMessage.removalCancelled);
          expect(rig.app.canCheckRetirement, isFalse);
          expect(find.text(ScreenCopy.removeThisWallet), findsOneWidget);
          expectNoSpinner();
        },
      );

      for (final status in [
        RetirementStatus.cancelled,
        RetirementStatus.removed,
      ]) {
        testWidgets(
          'pending recheck retains the prior result until $status $variant',
          (tester) async {
            final rig = await mount(tester, brightness, reduced);
            final query = Completer<RetirementStatus>();
            var queries = 0;
            rig.retirement.onLaunch = (_) async =>
                throw const NativeFailure('retirement_unconfirmed');
            rig.retirement.onCancel = (_) async {
              if (queries++ == 0) return RetirementStatus.absent;
              return query.future;
            };
            await rig.app.launchRetirement();
            await _paint(tester);
            await tester.pumpAndSettle();
            final title = find.text(ScreenCopy.checkWalletRemoval);
            final detail = find.text(
              AppCopy.message(AppMessage.removalUnconfirmed),
            );
            final recheck = vaultControl(VaultSemanticIds.retirementRecheck);
            final close = vaultControl(VaultSemanticIds.actionClose);
            expect(title, findsOneWidget);
            expect(detail, findsOneWidget);
            final beforeTitle = tester.getRect(title);
            final beforeDetail = tester.getRect(detail);
            final beforeRecheck = tester.getRect(recheck);
            final beforeClose = tester.getRect(close);
            final id = rig.retirement.launches.single;
            expect(rig.retirement.cancellations, [id]);
            await tester.tap(recheck);
            await _paint(tester);
            expect(rig.app.retirementBusy, isTrue);
            expect(rig.retirement.cancellations, [id, id]);
            expect(title, findsOneWidget);
            expect(detail, findsOneWidget);
            expect(find.text(ScreenCopy.checkRemovalAgain), findsOneWidget);
            expect(tester.getRect(title), beforeTitle);
            expect(tester.getRect(detail), beforeDetail);
            expect(tester.getRect(recheck), beforeRecheck);
            expect(tester.getRect(close), beforeClose);
            expectNoSpinner();
            expect(
              tester
                  .widget<foundation.VaultButton>(
                    find.ancestor(
                      of: recheck,
                      matching: find.byType(foundation.VaultButton),
                    ),
                  )
                  .onPressed,
              isNull,
            );
            expect(
              tester
                  .widget<TextButton>(
                    find.descendant(
                      of: close,
                      matching: find.byType(TextButton),
                    ),
                  )
                  .onPressed,
              isNull,
            );
            for (final action in [recheck, close]) {
              expect(
                tester
                    .getSemantics(action)
                    .getSemanticsData()
                    .hasAction(SemanticsAction.tap),
                isFalse,
              );
              await tester.tapAt(tester.getCenter(action));
            }
            tester.semantics.performAction(
              vaultSemanticsControl(VaultSemanticIds.retirementRecheck),
              SemanticsAction.tap,
              checkForAction: false,
            );
            await tester.sendKeyEvent(LogicalKeyboardKey.enter);
            await tester.sendKeyEvent(LogicalKeyboardKey.space);
            unawaited(tester.binding.handlePopRoute());
            await _paint(tester);
            expect(rig.retirement.launches, [id]);
            expect(rig.retirement.cancellations, [id, id]);
            expect(rig.app.stage, AppStage.retirement);
            query.complete(status);
            await _paint(tester);
            if (status == RetirementStatus.cancelled) {
              expect(rig.app.stage, AppStage.retirement);
              expect(rig.app.retirementMessage, AppMessage.removalCancelled);
              expect(rig.app.canCheckRetirement, isFalse);
              expect(find.text(ScreenCopy.removeThisWallet), findsOneWidget);
            } else {
              expect(rig.app.stage, AppStage.walletRemoved);
              expect(find.byType(RetirementScreen), findsNothing);
              expect(rig.app.hasLockedVault, isFalse);
            }
            expect(rig.app.retirementBusy, isFalse);
            expect(rig.retirement.launches, [id]);
            expect(rig.retirement.cancellations, [id, id]);
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  }
}
