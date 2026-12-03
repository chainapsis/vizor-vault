import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_sheet.dart';
import 'package:vizor_vault/features/scanning/widgets/scan_permission_page.dart';
import 'package:vizor_vault/features/scanning/widgets/shared_scan_layout.dart';

import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

void main() {
  setUpAll(loadCaptureFonts);
  for (final viewport in [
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
          if (viewport.textScale == 1) {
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
            expect(mark.top - tester.getRect(heading).bottom, closeTo(40, .01));
            expect(title.top - mark.bottom, closeTo(20, .01));
            expect(body.top - title.bottom, closeTo(12, .01));
          }
          if (pending) {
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
            expect(action.hitTestable(), findsOneWidget);
            final closeRect = tester.getRect(close);
            await tester.drag(
              find.byType(SingleChildScrollView),
              const Offset(0, -1000),
            );
            await tester.pumpAndSettle();
            expect(tester.getRect(close), closeRect);
            expect(action.hitTestable(), findsOneWidget);
            await tester.tap(action);
            expect(actions, 1);
          }
          await tester.tap(close);
          expect(closes, 1);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
