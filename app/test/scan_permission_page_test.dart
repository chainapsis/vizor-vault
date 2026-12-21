import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_sheet.dart';
import 'package:vizor_vault/core/design/widgets/scroll_affordance.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart' show Dock;
import 'package:vizor_vault/features/scanning/widgets/scan_permission_page.dart';
import 'package:vizor_vault/features/scanning/widgets/shared_scan_layout.dart';

import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

SemanticsData closeButtonData(WidgetTester tester, Finder close) {
  final buttons = <SemanticsData>[];
  void visit(SemanticsNode node) {
    final data = node.getSemanticsData();
    if (data.flagsCollection.isButton) buttons.add(data);
    node.visitChildren((child) {
      visit(child);
      return true;
    });
  }

  visit(tester.getSemantics(close));
  expect(buttons, hasLength(1));
  return buttons.single;
}

void main() {
  setUpAll(loadCaptureFonts);
  const fold = Size(864, 800);
  for (final viewport in [
    (
      name: 'fold-light',
      size: fold,
      textScale: 1.0,
      brightness: Brightness.light,
    ),
    (
      name: '390-light',
      size: const Size(390, 844),
      textScale: 1.0,
      brightness: Brightness.light,
    ),
    (
      name: '320-200-light',
      size: const Size(320, 740),
      textScale: 2.0,
      brightness: Brightness.light,
    ),
    (
      name: 'small-200-light',
      size: const Size(320, 568),
      textScale: 2.0,
      brightness: Brightness.light,
    ),
    (
      name: 'landscape-200-light',
      size: const Size(740, 320),
      textScale: 2.0,
      brightness: Brightness.light,
    ),
  ]) {
    for (final state in ['pending', 'retry', 'denied']) {
      testWidgets(
        'request permission $state stays fullscreen ${viewport.name}',
        (tester) async {
          configureCaptureViewport(tester, viewport, safeArea: true);
          if (viewport.size == fold) {
            tester.view.displayFeatures = [
              ui.DisplayFeature(
                bounds: const Rect.fromLTWH(420, 0, 24, 800),
                type: ui.DisplayFeatureType.hinge,
                state: ui.DisplayFeatureState.postureHalfOpened,
              ),
            ];
            addTearDown(tester.view.resetDisplayFeatures);
          }
          var closes = 0, actions = 0;
          final pending = state == 'pending';
          final denied = state == 'denied';
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light),
              home: SharedScanPresentation(
                requestViewfinder: true,
                permissionPending: pending,
                permissionRequired: !pending,
                cameraDenied: denied,
                camera: const SizedBox.shrink(),
                message: ScreenCopy.allowCameraAccess,
                onCancel: () async {
                  closes++;
                },
                permissionSupport: const Text('Details for support'),
                permissionFooter: const Text('Close request'),
                bottomNavigationBar: ScanPermissionAction(
                  label: denied ? ScreenCopy.openSettings : ScreenCopy.tryAgain,
                  identifier: denied
                      ? VaultSemanticIds.actionOpenSettings
                      : VaultSemanticIds.actionRetry,
                  onPressed: () {
                    actions++;
                  },
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.byType(ScanPermissionPage), findsOneWidget);
          if (viewport.size == fold) {
            expect(
              tester.getRect(find.byType(ScanPermissionPage)),
              const Rect.fromLTWH(0, 0, 420, 800),
            );
          }
          expect(find.byType(VaultFloatingSheet), findsNothing);
          expect(find.text('Details for support'), findsNothing);
          expect(find.text('Close request'), findsNothing);
          final heading = find.text(ScreenCopy.scanRequest);
          expect(Theme.of(tester.element(heading)).brightness, Brightness.dark);
          final close = vaultControl(VaultSemanticIds.requestCancel);
          expect(close.hitTestable(), findsOneWidget);
          expect(tester.getSize(close), const Size.square(48));
          expect(
            tester.getRect(heading).left,
            lessThan(tester.getRect(close).left),
          );
          expect(
            tester.getSize(find.byKey(const ValueKey('scan-permission-mark'))),
            const Size.square(56),
          );
          {
            final mark = tester.getRect(
              find.byKey(const ValueKey('scan-permission-mark')),
            );
            final title = tester.getRect(
              find.text(
                denied
                    ? ScreenCopy.allowCameraToScan
                    : ScreenCopy.cameraAccessNeeded,
              ),
            );
            final body = tester.getRect(
              find.text(
                denied
                    ? ScreenCopy.cameraSettingsGuidance
                    : ScreenCopy.allowCameraAccess,
              ),
            );
            final bodyViewport = tester.getRect(find.byType(ScrollAffordance));
            final scroll = tester.state<ScrollableState>(
              find.byType(Scrollable),
            );
            if (scroll.position.maxScrollExtent == 0) {
              expect(
                (mark.top + body.bottom) / 2,
                closeTo(bodyViewport.center.dy, .01),
              );
            } else {
              expect(mark.top, greaterThanOrEqualTo(bodyViewport.top + 24));
            }
            expect(title.top - mark.bottom, closeTo(20, .01));
            expect(body.top - title.bottom, closeTo(12, .01));
          }
          expect(find.byTooltip(ScreenCopy.close), findsNothing);
          final semantics = tester.ensureSemantics();
          try {
            await tester.pump();
            expect(closeButtonData(tester, close).label, ScreenCopy.close);
            expect(closeButtonData(tester, close).tooltip, isEmpty);
            if (pending && viewport.name == '390-light') {
              final pointer = await tester.startGesture(
                tester.getCenter(close),
              );
              await tester.pump(const Duration(seconds: 1));
              expect(find.byType(Tooltip), findsNothing);
              await pointer.cancel();
            }
          } finally {
            semantics.dispose();
          }
          if (pending) {
            expect(find.byType(Dock), findsNothing);
            expect(vaultControl(VaultSemanticIds.actionRetry), findsNothing);
            expect(
              vaultControl(VaultSemanticIds.actionOpenSettings),
              findsNothing,
            );
            await tester.drag(
              find.byType(SingleChildScrollView),
              const Offset(0, -1000),
            );
            await tester.pumpAndSettle();
            expect(
              tester.getRect(find.text(ScreenCopy.allowCameraAccess)).bottom,
              lessThanOrEqualTo(viewport.size.height - 34),
            );
          } else {
            final action = vaultControl(
              denied
                  ? VaultSemanticIds.actionOpenSettings
                  : VaultSemanticIds.actionRetry,
            );
            expect(find.byType(Dock), findsOneWidget);
            expect(action.hitTestable(), findsOneWidget);
            final actionRect = tester.getRect(action);
            final closeRect = tester.getRect(close);
            await tester.drag(
              find.byType(SingleChildScrollView),
              const Offset(0, -1000),
            );
            await tester.pumpAndSettle();
            expect(tester.getRect(close), closeRect);
            expect(tester.getRect(action), actionRect);
            expect(action.hitTestable(), findsOneWidget);
            await tester.tap(action);
            expect(actions, 1);
          }
          final guidance = find.text(
            denied
                ? ScreenCopy.cameraSettingsGuidance
                : ScreenCopy.allowCameraAccess,
          );
          expect(
            tester.getRect(guidance).bottom,
            lessThanOrEqualTo(
              tester.getRect(find.byType(ScrollAffordance)).bottom - 24 + .01,
            ),
          );
          await tester.tap(close);
          expect(closes, 1);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
  testWidgets(
    'disabled permission Close keeps its identifier without cancellation',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      var closes = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: SharedScanPresentation(
            requestViewfinder: true,
            permissionPending: true,
            cancelEnabled: false,
            camera: const SizedBox.shrink(),
            message: ScreenCopy.allowCameraAccess,
            onCancel: () async {
              closes++;
            },
          ),
        ),
      );
      final semantics = tester.ensureSemantics();
      try {
        await tester.pumpAndSettle();
        final close = vaultControl(VaultSemanticIds.requestCancel);
        expect(close, findsOneWidget);
        final data = closeButtonData(tester, close);
        expect(data.label, ScreenCopy.close);
        expect(data.tooltip, isEmpty);
        expect(data.hasAction(SemanticsAction.tap), isFalse);
        final icon = tester.widget<IconButton>(
          find.descendant(of: close, matching: find.byType(IconButton)),
        );
        expect(icon.onPressed, isNull);
        expect(find.byType(Dock), findsNothing);
        expect(closes, 0);
        expect(tester.takeException(), isNull);
      } finally {
        semantics.dispose();
      }
    },
  );
}
